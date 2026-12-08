import UIKit

// ===== beary 原生「我的」页（只此一文件）=====
// 2026-12-07 Li 定「头全撤，只留模块」：头部（封面／头像／名字／签名／
// 城市／年龄／handle／公开计数／回应墙）与日记／收藏 tab、日记列表全撤；
// 只留模块区（去年的对话／写作热力／写作统计／那年今日／随机漫步／年度回顾／
// 加载失败重试行）＋照片墙＋日记地图行。置顶入口已搬到时间线卡片 ••• 菜单，
// 收藏功能已删（审计 #12），编辑资料已挪进设置页。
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
//   signature, city, age}；by-handle 另可能带 moved_from / moved_to（30 天内改名信号）。
//   两接口均为公开数据、免登录；查不到人返回 404。
// - 模块页（2026-12-07 Li 定：头全撤，只留模块）：模块区（去年的对话、
//   写作热力、写作统计、那年今日、随机漫步、年度回顾、加载失败重试行）
//   ＋照片墙＋日记地图行；页眉只放齿轮（onOpenAccountSettings 进设置页）；
//   编辑资料在设置页内；他人主页已删（审计 #4），本页恒为本人。
// - 回调约定（容器接线，本文件只定义）：模块卡点按走 onOpenEntry；
//   未登录时走 onRequireLogin；齿轮走 onOpenAccountSettings 打开设置页。
// - BearyAPI 回调不在主线程：本文件所有碰 UI 的回调一律 DispatchQueue.main.async。

// MARK: - 个人主页资料模型（CodingKeys 显式映射，避免裸 `id` 属性名）

struct BearyUserProfile: Decodable {
    var profileIdValue: Int?
    var displayName: String?
    var handle: String?
    var avatarUrl: String?
    var coverUrl: String?
    var createdAt: Int?
    var diaryCount: Int?
    var likesReceived: Int?
    var emotesReceived: [EmoteCount]?
    var emotesTotal: Int?
    var plus: Bool?
    var plusFree: Bool?
    var movedFrom: String?
    var movedTo: String?
    /// 批 D 个人签名：users 表 signature 列，beary Worker 公开资料读口下发
    /// （惰性建列，未设为 null）；本页只做展示（2026-10-30 起编辑统一走
    /// 编辑资料页签名行，见 BearyEditProfileViewController；写口为 accounts
    /// Worker PUT /api/account/profile 的 signature 字段，分支待补，见 PR 说明）。
    var signature: String?
    /// 城市（只显市）：日记 Worker 公开资料读口下发（服务端加城市字段的
    /// diff 待部署，未下发时为 nil）；本页只做展示，无值时整行不出现。
    var city: String?
    /// 周岁年龄（2026-11-20 17:31 Li 定、17:38 纠正：个人主页上本人与他人
    /// 一律只看年龄，如“21岁”；具体出生日期只在编辑资料页那一行显示）：
    /// 服务端按 birthday_year/month/day 以北京时间今天算好下发；
    /// 三项缺一即 null，该行不显示。出生年月日本身不下发。
    var age: Int?
    /// 32 注销口径：已注销判定（App 侧唯一信号，后端 profile 不下发 deleted 字段）。
    /// 注销 sweep 把 display_name 精确写成“已注销用户”，profilePayload 对
    /// deleted 用户恒置 handle/avatar 为 null；活号 handle 永不为空，故
    /// “名 == 已注销用户 且 handle 为空”即已注销。活号即使把昵称改成
    /// 同款文字，handle 非空也不会误判。冷静期内（delete_at 未到、
    /// deleted 仍为 0）不判已注销，个人页一切照常，期满后才变已注销态。
    var isDeletedAccount: Bool {
        displayName == "已注销用户" && (handle ?? "").isEmpty
    }

    // R3 根因修复：BearyAPI 的 decoder 用 convertFromSnakeCase（BearyAPI.swift
    // 约 267 行），会先把服务端 display_name/avatar_url 等转成 camelCase 再匹配；
    // 此前这里写了 snake_case rawValue，与策略叠加后全部多词字段恒为 nil
    // （名退化为 TA、handle 隐藏、头像变首字母、统计全为 —）。
    // 修法与 TrashItem 既有规矩一致：只写 camelCase 名，唯一保留的显式映射
    // 是 profileIdValue = "id"（属性名避裸 id，服务端键本身就是 id，不受策略影响）。
    enum CodingKeys: String, CodingKey {
        case profileIdValue = "id"
        case displayName
        case handle
        case avatarUrl
        case coverUrl
        case createdAt
        case diaryCount
        case likesReceived
        case emotesReceived
        case emotesTotal
        case plus
        case plusFree
        case movedFrom
        case movedTo
        case signature
        case city
        case age
    }
}

// MARK: - BearyAPI 扩展（只用既有 request 风格，不自创网络层）

extension BearyAPI {
    /// GET /beary/api/users/:id/profile（公开、免登录；404 = 该用户不存在）。
    func fetchUserProfile(userIdValue: Int, completion: @escaping (Result<BearyUserProfile, APIError>) -> Void) {
        request("/beary/api/users/\(userIdValue)/profile", completion: completion)
    }

    /// GET /beary/api/users/by-handle/:handle（公开、免登录；404 = 查无此人；
    /// 30 天内改名时响应带 moved_from / moved_to，调用方可用它提示对方已改名）。
    func fetchUserProfile(handleValue: String, completion: @escaping (Result<BearyUserProfile, APIError>) -> Void) {
        let safeHandle = handleValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? handleValue
        request("/beary/api/users/by-handle/\(safeHandle)", completion: completion)
    }
}

// MARK: - 个人主页

/// 批 C 照片项：所属日记 + 图 key（灯箱“查看日记”凭 entry 回详情）。
struct BearyProfilePhotoItem {
    var entry: Entry
    var imageKey: String
}

/// 110：个人页表专用滚动视图。个人页表 delaysContentTouches=false
/// （按钮按下立即响应）时，从照片墙按钮（大面积 UIControl）上起滑会
/// 滑不动——系统默认 touchesShouldCancel 对 UIControl 返回 false，
/// 手指先按住图片再拖动时滚动视图抢不到触摸（BearyCalloutPicker 横滑条
/// 同款先例，见该文件注释）。本子类一律返回 true：拖动即取消按钮跟踪
/// 并滚动，点按不动仍正常触发 touchUpInside；照片按钮本就无长按行为，
/// 点按与长按原有行为不变。只改本页表，不动首页/时间线表。

class BearyProfileViewController: UIViewController {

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
    private var profileSubpageEdgeDismiss: BearyEdgeDismissController?
    /// C4：当前打开的地图子页弱引用（openDiaryMap 内赋值，
    /// pop 后自动置空）。详情编辑/删除/可见性变化由容器扇到本页
    /// applyEditedEntry/removeDeletedEntry 时，本页再按 id 转发给子页——
    /// 容器不持有子页。
    private weak var presentedMapVC: BearyDiaryMapViewController?
    /// C4：当前打开的全量照片页弱引用（morePhotosButtonTapped 内赋值，
    /// dismiss 后自动置空）。详情编辑/删除/可见性变化由容器扇到本页
    /// applyEditedEntry/removeDeletedEntry 时，本页再按 id 转发给照片页——
    /// 容器不持有照片页（与地图同款）。
    private weak var presentedPhotosVC: BearyProfilePhotosViewController?


    /// C2：齿轮直达设置页，容器接线到设置页（presentSettings）。
    var onOpenAccountSettings: (() -> Void)?


    // MARK: - 目标与观看者

    private let viewerUserIdValue: Int?

    /// 打开「我的」页：viewer 为 nil（未登录）时不拉数据、直接走 onRequireLogin。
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
    private var modulesProfileId: Int?
    /// 语料代次：每次刷新 +1；在途旧代次回包直接丢弃，防切账号后旧页覆盖新语料。
    private var modulesGeneration = 0
    /// 已拉到的作者条目（分页累积、按 id 去重）；未完成且无部分态时 renderModules
    /// 不画卡——半截语料的空白是假空白，会撒谎；部分态（缓存快照 / 游标缺失）
    /// 时照常画已有语料，但重试行明示未完整，不冒充全量聚合。
    private var modulesCorpus: [Entry] = []
    private var modulesCorpusComplete = false
    /// 新一轮 06：当前展示的语料是“未完整”的——本地缓存快照（未被网络核对）
    /// 或游标缺失截断的已加载部分。renderModules 遇此旗时照常画已有语料
    /// 各卡，重试行明示“只加载了部分日记，请重试”；网络全量到齐 / 失败态
    /// 接管时复位（失败态自带同款明示，不再需要本旗）。
    private var modulesCorpusPartial = false
    /// r17-C7：统计卡磁盘快照——最近一次完整语料算出的数字、年度分组与
    /// 那年今日条目；语料未到齐时先显快照，新语料到齐后替换。只缓存本人页。
    private var cachedStatsSnapshot: BearyProfileStatsCache.Snapshot?
    /// r17-C7：当前统计卡是否正显快照（刷新失败时保留快照数字并标明
    /// “显示的是上次的数据”，不清空）。
    private var showingCachedStats = false
    /// r17-C7：上次渲染「那年今天」的北京时间日期（yyyy-MM-dd）——跨
    /// 0 点停留本页时与今日比对，变了即藏旧卡、重拉新语料。
    private var lastBeijingDateRendered: String?
    /// 那年今日锚点走查看设备时区：上次渲染「那年今天」的设备时区日期
    /// （yyyy-MM-dd，.current），与 lastBeijingDateRendered 同口径并行比对。
    private var lastDeviceDateRendered: String?
    /// 113 模块分页失败态：失败不再静默全灭——本轮已拉到的页（或旧全量语料）
    /// 照常渲染，另加重试行明示失败；从未拉到页时只显重试行。
    private var modulesLoadFailed = false
    /// 113 重试在途：重试行显加载态、重试钮禁用，成功/失败回包后复位。
    private var modulesRetrying = false
    /// 自动重试一次（模块语料）：分页失败时静默重拉一次；语料到齐后复位。
    private var modulesAutoRetryUsed = false
    /// 随机漫步当前卡片与上一次 id（换篇排除上一篇；语料刷新后当前卡仍在池内则保留，
    /// 不在用户眼皮底下换卡；单篇池换不出新篇时换篇按钮只提示、不跳空卡）。
    private var currentWalkEntry: Entry?
    private var lastWalkId: String?
    /// 随机漫步换篇过渡令牌：正在淡变的目标篇 id。连续点按时新点按改写
    /// 该令牌，旧过渡完成回调凭此丢弃，绝不把旧篇内容写进新卡；
    /// beginFromCurrentState 使新过渡从当前呈现态接手，可随时打断。
    private var randomWalkSwapEntryId: String?
    /// 那年今日同年多篇展开态（默认收起）。
    private var thisDayExpanded = false
    /// 那年今日展开列表行内联 GIF 覆盖层：按 entry id 登记；section
    /// 每次重建时整批 clear（见 renderThisDayWithEntries），行被摘掉
    /// 不留 overlay、不漏播。
    private var thisDayRowGIFOverlays: [String: BearyInlineGIFOverlay] = [:]
    /// 那年今日展开钮收起态文案（按年展开：「展开各年 N 篇」/「查看各年」；
    /// 展开栈里既有年份小标题又有篇行，行数 ≠ 篇数，收起文案须由渲染时记下、
    /// 不再由 thisDayExpandTapped 现算）。
    private var thisDayExpandCollapsedTitle = ""
    /// 本页只显本人模块：他人主页已删（审计 #4），恒为本人。
    private var isOwnProfile: Bool { true }

    /// 审计-个人页设置：互关判定（主列表 / 照片区 / 脚部模块过滤共用）。
    /// 2026-12-06 本地优先收窄：关注／好友全删，互关不再存在，恒为 false；
    /// 调用方传参口径不动，过滤逻辑按非互关走。
    private var isMutualFriend: Bool { false }


    // MARK: - 批 C：展示层（日记截断 3 篇 + 照片区；模型 diary/saved 一字不动）

    /// 单篇是否计入“最新 3 篇 / 照片区”：排除私密占位、纯心情未写字项
    /// （无正文、无标题、无图、无引用）；他人页只计公开篇（服务端已过滤，
    /// 这里再守一道，isPublic 缺失按非公开算）。
    /// 审计-个人页设置（与脚部模块 visibleEntries 统一口径）：非作者视角下
    /// 仅好友篇只在互关时放行（isMutualFriend 恒为 false，见本页同名属性；
    /// 2026-12-06 本地优先收窄：关注／好友全删，互关不再存在）。
    /// 服务端 scope 口径仍需抓包核对，App 侧不依赖服务端单点过滤。
    static func isProfileDiaryDisplayable(entry: Entry, isOwnProfile: Bool, isMutualFriend: Bool = false) -> Bool {
        if entry.placeholder == true { return false }
        if isOwnProfile == false {
            if entry.isFriendsOnly {
                if !isMutualFriend { return false }
            } else if entry.isPublic != true {
                return false
            }
        }
        let textValue = (entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let titleValue = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasImages = (entry.images ?? []).contains(where: { !$0.isEmpty })
        let hasQuote = (entry.quoteId ?? "").isEmpty == false
        return !textValue.isEmpty || !titleValue.isEmpty || hasImages || hasQuote
    }

    /// 展示用日记：过滤后按创建时间倒序（createdAt 缺失按 0 计、排最后；
    /// 同毫秒保持服务端原顺序）。赞过/收藏 tab 不走这里，顺序一字不动。
    /// 置顶优先（2026-11-03 单槽位口径）：置顶篇（至多 1 篇）排最前、其余仍按
    /// createdAt 倒序——服务端已按置顶优先排，本处只防本地 createdAt 排序冲掉
    /// 置顶顺序，不做二次全量重排；置顶篇的 pinned 位由列表接口下发。
    static func sortedDisplayableDiaryEntries(from entries: [Entry], isOwnProfile: Bool, isMutualFriend: Bool = false) -> [Entry] {
        let filtered = entries.filter { isProfileDiaryDisplayable(entry: $0, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend) }
        return filtered.enumerated().sorted(by: { left, right in
            if left.element.isPinned != right.element.isPinned { return left.element.isPinned }
            let leftMs = left.element.createdAt ?? 0
            let rightMs = right.element.createdAt ?? 0
            if leftMs != rightMs { return leftMs > rightMs }
            return left.offset < right.offset
        }).map { $0.element }
    }

    /// 照片项：按所属日记时间倒序，同日记多图按原顺序；无图日记跳过。
    /// 他人相册按公开态过滤；本人相册按作者权限处理，不过滤；
    /// 仅好友篇只按互关门控。
    /// 日记筛选（isProfileDiaryDisplayable）一字不动。
    static func profilePhotoItems(from entries: [Entry], isOwnProfile: Bool, isMutualFriend: Bool = false) -> [BearyProfilePhotoItem] {
        var items: [BearyProfilePhotoItem] = []
        for entryValue in sortedDisplayableDiaryEntries(from: entries, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend) {
            if !isOwnProfile, !entryValue.isFriendsOnly, entryValue.isPublic != true { continue }
            for imageKey in entryValue.images ?? [] {
                if imageKey.isEmpty == false {
                    items.append(BearyProfilePhotoItem(entry: entryValue, imageKey: imageKey))
                }
            }
        }
        return items
    }

    /// 日记 tab 展示的日记（最新 3 篇）；赞过/收藏 tab 仍为原有全量模型。

    /// “更多日记”按钮行是否显示：仅日记 tab、有展示日记、且为本人页。
    /// 他人页没有“本人时间线”可跳（时间线页只显观看者自己的时间线），
    /// 故他人页不显示该按钮——3 篇公开 + 照片区结构仍与本人页相同。

// MARK: - 照片墙：数据源 = 模块语料（作者全量分页结果），不再单独立页拉取。

    /// 照片墙数据源：首屏 + 溢出页，按 id 去重（直接落点单篇可能与溢出页重叠）。
    /// 照片墙数据源：模块语料即作者全量分页结果，照片墙直接复用，不再单独立页拉取。
    private var photoWallSourceEntries: [Entry] {
        modulesCorpus
    }

    private var photoWallPhotosValue: [BearyProfilePhotoItem] {
        return BearyProfileViewController.profilePhotoItems(from: photoWallSourceEntries, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend)
    }

    /// 照片墙基础签名：日记 ID + 可见性 + 公开态 + 全部图片 key（墙按全部
    /// 图片铺，只比首图不够）；任一变化即基础变。


    private var photosWallItems: [BearyProfilePhotoItem] {
        return Array(photoWallPhotosValue.prefix(6))
    }

    /// 照片脚部缓存：签名 = 墙内 6 张 key + 全量张数 + 脚部宽度；
    /// 数据未变时复用旧视图，不重建、不重下图（防切 tab / 回填时墙闪一下）。
    private var cachedPhotosFooterView: UIView?
    private var cachedPhotosFooterSignature: String?
    /// 审计-个人页设置：照片墙淡入去重——上次已淡入过的墙签名，签名不变不重播。
    private var lastPhotosFooterFadeSignature: String?
    /// 第三轮第 7 项：照片墙单格加载失败的图 key 集合（失败格显“重试”文案，
    /// 点按只重拉该格；成功即摘除；墙重建时按 key 重新比对，旧 key 不命中即自然失效）。
    private var photosWallFailedKeys = Set<String>()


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
            case .none: return "默认"
            case .halloween: return "万圣节"
            case .spring: return "春节"
            case .china: return "中国 · 归舟"
            case .usa: return "美国 · 夜班车"
            case .japan: return "日本 · 海风候车室"
            case .germany: return "德国 · 莱茵缆车"
            case .canada: return "加拿大 · 冰湖水上飞机"
            case .korea: return "韩国 · 韩屋盾风筝"
            case .qixi: return "七夕 · 鹊桥"
            case .christmas: return "圣诞 · 壁炉"
            case .newyear: return "元旦 · 烟花"
            case .easter: return "复活节 · 彩蛋"
            case .lantern: return "元宵 · 花灯"
            case .midautumn: return "中秋 · 玉兔"
            case .muertos: return "亡灵节 · 糖骷髅"
            }
        }
    }


    /// 2026-12-06 本地优先收窄：拉黑已死，本回调不再触发，只留作容器接线口
    /// （SceneDelegate.swift:3735、4568 仍赋值）；SceneDelegate 清理后可删。

    // MARK: - 头像行动作：齿轮（仅本人）；头像行分享已按 1:1 去掉，modal 态走顶栏分享

    private lazy var gearButton: UIButton = {
        // R9-A：齿轮图-only、40×40（图标 19pt）：换 Hit44 后热区扩到 44
        // （每侧 2pt）。
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        // 2026-10-28 Li 令：设置钮图标语义换回齿轮（icon_settings），不再用三点
        // （此前 I1 按网页 pfGearBtn 的 beary-more 用 icon_more；现以 Li 口径为准）。
        buttonValue.setImage(BearyIconImages.image(named: "icon_settings", pointSize: 24), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = "设置"
        buttonValue.layer.borderWidth = 1
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.addTarget(self, action: #selector(gearButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// 模块页最小页眉：只放齿轮（进设置页），高 44，列宽与模块层同款
    /// （≤820 全宽、≥821 居中 600）。
    private let pageHeaderView: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = BearyColors.bg
        return viewValue
    }()

    private lazy var pageHeaderLeadingConstraint: NSLayoutConstraint = pageHeaderView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    private lazy var pageHeaderTrailingConstraint: NSLayoutConstraint = pageHeaderView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    private lazy var pageHeaderCenterXConstraint: NSLayoutConstraint = pageHeaderView.centerXAnchor.constraint(equalTo: view.centerXAnchor)
    private lazy var pageHeaderWidthConstraint: NSLayoutConstraint = pageHeaderView.widthAnchor.constraint(equalToConstant: 600)


    // MARK: - 小熊回应墙（emotes_total > 0 才显示）


    /// 模块容器（tab 区挪位后：标签之后）：内为纵向 stack，各卡按预览顺序排列；
    /// 单卡隐藏即从 stack 塌掉（UIStackView 对 hidden 的 arrangedSubview 不占位），
    /// 各卡全隐藏时容器本身以 0 高约束塌掉，不留空标题区。
    private let modulesContainer: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = .clear
        viewValue.isHidden = true
        // 模块区与日记区交界（2026-11-30 Li 定）：容器顶角 38pt、同弹窗。
        // 裁剪落容器层：容器本身透明，但 clipsToBounds 会裁首张卡顶角成 38pt
        // 弧，卡片自身保持 12pt 不动；底角不裁（maskedCorners 只留上两角），
        // 末张卡底角仍是自己的 12pt。抽屉态与脚部态共用同一容器，一处生效。
        viewValue.layer.cornerRadius = BearySheetChrome.topCornerRadius
        viewValue.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        viewValue.clipsToBounds = true
        return viewValue
    }()

    private let modulesStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 16
        stackValue.alignment = .fill
        return stackValue
    }()

    /// 写作统计卡：2×2 小数字格 + 最常用心情 / 天气行（小数字，不做报表）。
    private let statsCard = BearyProfilePersonalModulesCard(title: "写作统计")
    /// 写作热力图模块：GitHub 式 27 周 × 7 天格子，放写作统计卡上方（预览 v5 定版）。
    private let heatmapView = BearyHeatmapView()
    private let statsTotalValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    private let statsCharsValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    private let statsSlotValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    private let statsStreakValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    private let statsMoodWeatherLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        return labelValue
    }()

    /// 写作统计 2×2 网格的两行：超大字号时改单列（见 updateStatsGridLayout）。
    private var statsGridRowTop: UIStackView?
    private var statsGridRowBottom: UIStackView?
    /// 写作统计网格分隔线：横竖各一根 0.5pt 细线（BearyColors.line）；超大字号
    /// 单列时竖线隐藏、横线仍隔开上下两组（见 updateStatsGridLayout）。
    private var statsGridVerticalDivider: UIView?
    private var statsGridHorizontalDivider: UIView?

    /// 写作统计卡内词汇指纹紧凑版：当年 top 4 + 口径徽标行（只本人可见）。
    /// 词行本身不点；点词看篇数只在年报首屏主视觉里。年份取当年，缺当年时取最近有词条目的年，
    /// 词视图标题行自带年份，绝不把别年的词顶在当年名下。
    private let statsWordprintView = BearyWordprintView(mode: .compact)
    private var statsWordprintYear: Int?
    /// 词汇指纹在途代次：renderStats 每调一次即 +1；过期回调（旧语料 /
    /// 旧年份 / 旧账号）到达时凭此丢弃，绝不覆盖新结果。切号建新 VC 时
    /// 实例本身即换，代次另由 statsWordprintYear 复核年份。
    private var statsWordprintRequest = 0
    /// 写作统计在途代次：renderStats 每调一次即 +1；过期回调（旧语料 /
    /// 旧账号）到达时凭此丢弃，绝不覆盖新结果。
    private var statsRequest = 0
    /// 那年今日卡：主显最近一年当天最晚一篇；同年多篇时展开列表；往年今天
    /// 没写时显示解释性空态（不编造、不拿别的日子顶替），不整卡消失——
    /// 前提是语料非空（全新 0 篇用户整卡隐藏，见 renderThisDay）。
    private let thisDayCard = BearyProfilePersonalModulesCard(title: "那年今日")
    private let thisDayMetaLabel = BearyProfilePersonalModulesCard.metaLabel()
    private let thisDayTitleLabel = BearyProfilePersonalModulesCard.entryTitleLabel()
    private let thisDayBodyLabel = BearyProfilePersonalModulesCard.bodyLabel()
    /// 那年今日/随机一篇卡片标题/正文内联 GIF 覆盖层（卡片同款）：
    /// 无本层时 [gif:] 只显首帧静图。
    private let thisDayTitleGIFOverlay = BearyInlineGIFOverlay()
    private let thisDayBodyGIFOverlay = BearyInlineGIFOverlay()
    private let randomTitleGIFOverlay = BearyInlineGIFOverlay()
    private let randomBodyGIFOverlay = BearyInlineGIFOverlay()
    private let thisDayContentStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 6
        return stackValue
    }()
    /// 那年今日卡标签行（卡片 refreshTagsRow 同款）：横向滚动 chips，点按进
    /// 标签聚合页；无标签时整行隐藏、不占位。注意：行放在卡片内容栈里、
    /// 内容栈（带点按进详情手势）之外，chip 点按不触发进详情。
    private lazy var thisDayTagsStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        return stackValue
    }()
    private lazy var thisDayTagsScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.isHidden = true
        scrollValue.addSubview(thisDayTagsStack)
        NSLayoutConstraint.activate([
            thisDayTagsStack.topAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.topAnchor),
            thisDayTagsStack.bottomAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.bottomAnchor),
            thisDayTagsStack.leadingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.leadingAnchor),
            thisDayTagsStack.trailingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.trailingAnchor),
            thisDayTagsStack.heightAnchor.constraint(equalToConstant: 28),
        ])
        return scrollValue
    }()
    private lazy var thisDayTagsHeightConstraint: NSLayoutConstraint = {
        thisDayTagsScrollView.heightAnchor.constraint(equalToConstant: 28)
    }()
    private lazy var thisDayExpandButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setImage(BearyIconImages.image(named: "icon_chevron_down", pointSize: 14), for: .normal)
        buttonValue.setTitleColor(BearyColors.gray, for: .normal)
        buttonValue.tintColor = BearyColors.gray
        buttonValue.titleLabel?.font = UIFont.systemFont(ofSize: 13)
        buttonValue.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.iconTextGap, bottom: 0, right: 0)
        buttonValue.contentHorizontalAlignment = .leading
        buttonValue.addTarget(self, action: #selector(thisDayExpandTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        buttonValue.isHidden = true
        return buttonValue
    }()
    private let thisDayExpandStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 8
        stackValue.isHidden = true
        return stackValue
    }()
    private var thisDayMainEntry: Entry?

    /// 随机漫步卡：点卡片进详情；「换一篇」只换卡片不跳转（官方 shuffle
    /// 图标左侧 16pt + 文字，不用 icon_refresh 顶替）。
    /// 过去的自己对话（不新开页）：送达卡在模块栈顶，那年今日卡内留话区在卡内。
    /// 仅本人可见（isOwnProfile 门控）；游客 / 他人页整组隐藏，绝不渲染内容。
    private let pastSelfDeliveryCard = BearyProfilePersonalModulesCard(title: "去年的对话")
    private let pastSelfDeliveryStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 16
        return stackValue
    }()
    private let pastSelfThisDaySection: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 10
        stackValue.isHidden = true
        return stackValue
    }()
    private let pastSelfEntryIconView = PastSelfIconView(imagesetName: "icon_past_present", pointSize: 20)
    private lazy var pastSelfEntryButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("给一年前的自己留一句话", for: .normal)
        // 审计-个人页设置：橙色正文对比度约 2.20:1 低于 AA，改深橙文字 token；
        // 只改使用处颜色，不改橙色 token 值（橙底白字与图标 tint 不动）。
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .bold)
        buttonValue.contentHorizontalAlignment = .leading
        buttonValue.addTarget(self, action: #selector(pastSelfEntryTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    private let pastSelfEntryRow: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = 8
        stackValue.alignment = .center
        stackValue.isHidden = true
        return stackValue
    }()
    private let pastSelfComposeView = PastSelfComposeView(placeholder: "写给一年前的自己，不使用 AI…")
    private let pastSelfComposeHintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        return labelValue
    }()
    private lazy var pastSelfComposeSubmitButton: UIButton = {
        let buttonValue = BearyButton.make(style: .primaryPill(.ink), title: "留给明年的自己")
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(pastSelfComposeSubmitTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    private lazy var pastSelfComposeCancelButton: UIButton = {
        let buttonValue = BearyButton.make(style: .secondaryOutline(.regular), title: "取消")
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(pastSelfComposeCancelTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    private let pastSelfComposeButtonsRow: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = 10
        return stackValue
    }()
    private let pastSelfComposeSection: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 8
        stackValue.isHidden = true
        return stackValue
    }()
    private let pastSelfWaitingStatusLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = UIFont.systemFont(ofSize: 14, weight: .bold)
        // 审计-个人页设置：橙色正文改深橙文字 token（同 pastSelfEntryButton，token 值不动）。
        labelValue.textColor = BearyColors.ink
        // r25-48：未同步后缀（“仅保存在本机，等待同步”）较长，允许多行换行。
        labelValue.numberOfLines = 0
        return labelValue
    }()
    /// r21-A13：已留话状态行的官方对勾图标（icon_check 15pt，ink tint，
    /// 与编辑器草稿“已保存”状态组同口径）；文案只留文字，不再拼“✓”。
    /// 资产缺失时图标隐藏，状态行只剩文案，不留空位。
    private let pastSelfWaitingStatusIconView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = BearyColors.ink
        if let check = BearyIconImages.image(named: "icon_check", pointSize: 15) {
            imageView.image = check
        } else {
            imageView.isHidden = true
        }
        return imageView
    }()
    private let pastSelfWaitingStatusRow: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = 5
        stackValue.alignment = .center
        return stackValue
    }()
    /// 等待态同步说明（仅本设备行）：「仅保存在本设备，等待同步」；
    /// 已同步行不显示（原句即已同步态）。失败时改由重试钮接替本行。
    private let pastSelfSyncPendingLabel: UILabel = {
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
    private lazy var pastSelfSyncRetryButton: BearyHit44Button = {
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
    private let pastSelfWaitingBodyLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = UIFont.systemFont(ofSize: 14)
        labelValue.textColor = BearyColors.ink
        labelValue.numberOfLines = 0
        return labelValue
    }()
    private lazy var pastSelfRevokeButton: UIButton = {
        let buttonValue = BearyButton.make(style: .secondaryOutline(.regular), title: "撤回这句话")
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(pastSelfRevokeTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    private let pastSelfWaitingSection: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 8
        stackValue.isHidden = true
        return stackValue
    }()
    private let pastSelfDueNoteLabel: UILabel = {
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
    private var pastSelfComposingThisDay = false
    private var pastSelfThisDayDraft = ""
    private var pastSelfThisDayDeliverOn = ""
    /// 送达卡内正在「再回一句」的链 id（nil = 无展开）；草稿按链 id 存，防多串互串。
    private var pastSelfReplyingChainId: String?
    private var pastSelfReplyDrafts: [String: String] = [:]
    /// 09：送达卡回复输入框按 chainId 缓存——服务端回包重建各节时复用
    /// 同一个框，不再新建（新建会丢焦点与选区；正文由 pastSelfReplyDrafts 保住）。
    /// 只留仍有节的串，renderPastSelfDelivery 末尾过滤。
    private var pastSelfReplyComposeViews: [String: PastSelfComposeView] = [:]
    /// 创建在途守卫（按本地 id）：同步扫描与手动提交共用同一条创建任务——
    /// 现行两者调同一函数、无守卫，每调一次即发一次 POST，同一行会重复
    /// 创建；在途时后调者直接返回，等回包。
    private var pastSelfCreateInFlight: Set<String> = []
    /// 创建失败过的本地 id（仅网络/5xx，见 pastSelfCreateErrorIsRetryable）：
    /// 等待态行给「同步失败，点按重试」；业务码拒绝不进本集（不重试，
    /// 行仍只显「仅保存在本设备，等待同步」）。只记内存——重启后个人页
    /// 加载即重跑同步，失败会重新记入。
    private var pastSelfCreateFailedLocalIds: Set<String> = []
    /// 待撤回确认的 id：创建未回包时点的撤回记本地 id（服务端从未签发该
    /// id，不能拿本地 ps_… id 发撤回；创建回包一到即按服务端 id 补发，
    /// 见 pastSelfPushCreate 成功分支）；服务端已知行点的撤回记服务端
    /// id，撤回确认回包到了才提示「已撤回」（见 pastSelfPushRevoke）。
    private var pastSelfPendingRevokeLocalIds: Set<String> = []
    /// 已送达留话 id（已在送达卡里出现过）：回前台 / 时间显著变化时复核
    /// 日期，只有此前没出现过的刚到期 id 才滑入；旧行不再重复动画。
    private var pastSelfKnownDeliveredIds: Set<String> = []
    /// 送达卡当前栈内各节的链 id（与 pastSelfDeliveryStack 子视图一一对应，
    /// 供刚到期单节定点插入 / 原位替换时算位置；切目标时与展开态一起复位）。
    private var pastSelfDeliveredChainIds: [String] = []
    /// 送达卡去年原篇栏的内联 GIF 覆盖层：[gif:] 在 UILabel 里只剩首帧，
    /// 动画靠它逐帧换附件播；右栏今年留话没有图片 key，不配。按 chainId
    /// 各配一个：一个覆盖层一次只能绑一个 label，多条链并存时单例后绑
    /// 的会把先绑的视图帧算错。
    private var pastSelfOriginGIFOverlays: [String: BearyInlineGIFOverlay] = [:]

    /// 随机漫步卡：点卡片进详情；「换一篇」只换卡片不跳转（文字按钮——
    /// 洗牌图标官方包缺失，见本批缺图标清单，不用 icon_refresh 顶替）。
    private let randomCard = BearyProfilePersonalModulesCard(title: "随机漫步")
    private let randomMetaLabel = BearyProfilePersonalModulesCard.metaLabel()
    private let randomTitleLabel = BearyProfilePersonalModulesCard.entryTitleLabel()
    private let randomBodyLabel = BearyProfilePersonalModulesCard.bodyLabel()
    private let randomContentStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 6
        return stackValue
    }()
    /// 随机漫步卡标签行（那年今日卡同款）：横向滚动 chips，点按进标签聚合页；
    /// 无标签时整行隐藏、不占位；行放在内容栈（带点按进详情手势）之外。
    private lazy var randomTagsStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        return stackValue
    }()
    private lazy var randomTagsScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.isHidden = true
        scrollValue.addSubview(randomTagsStack)
        NSLayoutConstraint.activate([
            randomTagsStack.topAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.topAnchor),
            randomTagsStack.bottomAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.bottomAnchor),
            randomTagsStack.leadingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.leadingAnchor),
            randomTagsStack.trailingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.trailingAnchor),
            randomTagsStack.heightAnchor.constraint(equalToConstant: 28),
        ])
        return scrollValue
    }()
    private lazy var randomTagsHeightConstraint: NSLayoutConstraint = {
        randomTagsScrollView.heightAnchor.constraint(equalToConstant: 28)
    }()
    private lazy var randomShuffleButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("换一篇", for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .bold)
        buttonValue.setImage(BearyIconImages.image(named: "icon_shuffle", pointSize: 14), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.iconTextGap, bottom: 0, right: 0)
        // 展示审计 G2-08：次要操作改幽灵钮（透明底＋墨字＋细描边），
        // 不再用实心墨底抢随机日记本身的视觉重心。
        buttonValue.backgroundColor = .clear
        buttonValue.layer.borderWidth = 1
        buttonValue.layer.borderColor = BearyColors.line.cgColor
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.clipsToBounds = true
        buttonValue.addTarget(self, action: #selector(randomShuffleTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// 年度回顾入口卡：只本人可见；平时只显示今年已写篇数与连续天数，
    /// 点进年报最小版（BearyYearReviewViewController）。
    private let yearCard = BearyProfilePersonalModulesCard(title: "年度回顾")
    /// 113 模块分页失败重试行：surface2 底圆角行 + 灰字说明 + 现成重试 pill；
    /// 只在 modulesLoadFailed 时显，成功态永不进栈视觉（isHidden）。
    private lazy var modulesRetryLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        return labelValue
    }()
    private lazy var modulesRetryButton: BearyButton = {
        let buttonValue = BearyButton.retryPill()
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("重试", for: .normal)
        buttonValue.addTarget(self, action: #selector(modulesRetryTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    private lazy var modulesRetryRow: UIView = {
        let rowValue = UIView()
        rowValue.translatesAutoresizingMaskIntoConstraints = false
        rowValue.backgroundColor = BearyColors.surface2
        rowValue.layer.cornerRadius = 12
        rowValue.clipsToBounds = true
        rowValue.isHidden = true
        let stackValue = UIStackView(arrangedSubviews: [modulesRetryLabel, modulesRetryButton])
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = 8
        stackValue.alignment = .center
        rowValue.addSubview(stackValue)
        NSLayoutConstraint.activate([
            stackValue.topAnchor.constraint(equalTo: rowValue.topAnchor, constant: 8),
            stackValue.leadingAnchor.constraint(equalTo: rowValue.leadingAnchor, constant: 14),
            stackValue.trailingAnchor.constraint(equalTo: rowValue.trailingAnchor, constant: -14),
            stackValue.bottomAnchor.constraint(equalTo: rowValue.bottomAnchor, constant: -8),
        ])
        return rowValue
    }()
    private let yearSummaryLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.smallBodyFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        return labelValue
    }()
    private lazy var yearOpenButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("查看年度回顾", for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .bold)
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
    private let mapEntryRow: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = BearyColors.surface1
        viewValue.layer.cornerRadius = 12
        viewValue.layer.borderWidth = 0
        viewValue.clipsToBounds = true
        return viewValue
    }()

    private let mapEntryIconView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.image = BearyLocationIcon.image(pointSize: 20)
        v.tintColor = BearyColors.ink
        v.contentMode = .scaleAspectFit
        return v
    }()

    private let mapEntryLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.smallBodyFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.text = "日记地图"
        return lb
    }()

    private let mapEntryChevronView: UIImageView =
        BearyIconImageView.make(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))

    private lazy var mapEntryButton: UIButton = {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = "打开日记地图"
        button.addTarget(self, action: #selector(openDiaryMap), for: .touchUpInside)
        button.bearyAddPressFeedback()
        return button
    }()


    /// tab 与卡片贴在一起（2026-10-31）：模块容器已不在 header，改由
    /// refreshFooter 放进 tableFooterView（表格行下方、照片区之前），故
    /// 不再有模块顶约束；模块隐藏时只靠下面的 0 高约束塌掉。
    private lazy var modulesHeightConstraint: NSLayoutConstraint = modulesContainer.heightAnchor.constraint(equalToConstant: 0)
    /// 脚部模块宽度锚点（2026-10-31 真机报“我的页下方模块右侧被压缩”）：
    /// #257 前模块容器在 header 里有 leading+20/trailing-20 的宽度锚点；
    /// 搬到 tableFooterView 后那两个锚点被删，容器只剩内部 stack 边约束
    /// （+ 隐藏时才激活的 0 高约束），且 translates 仍为 false，
    /// 故 refreshFooter 手动设的 frame 在下一次布局时被引擎按内容内在宽度
    /// 重算，卡片缩到最宽一行内容的宽度、右侧被压窄。
    /// 修法：脚部每次重建容器时用这组约束把模块组宽度锚死在内容列宽上，
    /// 不再只靠 frame（容器每轮新建，旧约束随旧容器失效，激活前先关掉上一轮的）。
    private var modulesFooterTopConstraint: NSLayoutConstraint?
    private var modulesFooterLeadingConstraint: NSLayoutConstraint?
    private var modulesFooterWidthConstraint: NSLayoutConstraint?
    private var modulesFooterHeightConstraint: NSLayoutConstraint?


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
        guard viewerUserIdValue != nil else {
            // 未登录：不拉任何本人数据、不直接弹登录，登录交给引导态
            // “去登录”按钮（loginButtonTapped → onRequireLogin）。
            showLoginRequired()
            return
        }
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
        SceneDelegate.chrome?.setChromeHidden(false, animated: false)
    }

    /// 批 C 回页钩子：容器切页只改 isHidden、不触发 appearance 回调时，
    /// 容器在 showPage 切回 .me/.user 处显式调用——补 #220 的 tab 往返缺口：
    /// 切走时若封面正处下拉拉伸态，回页时强制回自然态，不留拉伸残影。
    func pageDidReturn() {
        // 左滑返回收尾兜底：完成分支在切页后复位 transform；若快速反向切回
        // 时复位尚未跑到，进页即复位（此时淡入刚起、视图仍不可见，不闪）。
        if view.transform != .identity {
            view.transform = .identity
        }
        // 回页恢复卡片 GIF 播放（容器切页不触发 appearance 回调，走本钩子）。
        setCardGIFOverlaysVisible(true)
    }


    /// 审计四轮增量 07：切 tab 离页钩子，与 pageDidReturn 对称——容器在
    /// 0.26s 交叉淡入完成回调（或减动效直接显隐分支）里调。离页停卡片 GIF 播放。
    func pageDidLeave() {
        setCardGIFOverlaysVisible(false)
    }

    /// 那年今日/随机一篇卡片 GIF 可见开关（pageDidReturn/Leave 共用）。
    private func setCardGIFOverlaysVisible(_ visible: Bool) {
        thisDayTitleGIFOverlay.setVisible(visible)
        thisDayBodyGIFOverlay.setVisible(visible)
        randomTitleGIFOverlay.setVisible(visible)
        randomBodyGIFOverlay.setVisible(visible)
        if visible {
            thisDayTitleGIFOverlay.update()
            thisDayBodyGIFOverlay.update()
            randomTitleGIFOverlay.update()
            randomBodyGIFOverlay.update()
        }
    }

    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：本页
    /// 为纯模块滚动页，无吸顶头，顶距恒 0——保留签名只为容器调用点不动。
    func applyHeaderTopInset(visible: Bool) {
        // no-op
    }

    /// 列宽：modal 态且仅 iPad 宽 ≥821 时内容列 600 居中（D-1）；容器页态 view 本身
    /// 已被容器锁 600（宽 <821），不加第二层收窄。
    private var isDesktopColumn: Bool {
        BearyDesktop.isWide(view.bounds.width)
    }

    private var headerWidthValue: CGFloat {
        if isDesktopColumn {
            return 600
        }
        return view.bounds.width
    }

    private func updateColumnLayout() {
        let desktop = isDesktopColumn
        // 模块层与页眉同列宽（iPad 600 居中、窄屏全宽）。
        moduleLeadingConstraint.isActive = !desktop
        moduleTrailingConstraint.isActive = !desktop
        moduleCenterXConstraint.isActive = desktop
        moduleWidthConstraint.isActive = desktop
        pageHeaderLeadingConstraint.isActive = !desktop
        pageHeaderTrailingConstraint.isActive = !desktop
        pageHeaderCenterXConstraint.isActive = desktop
        pageHeaderWidthConstraint.isActive = desktop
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
            refreshFooter()
        }
    }


    /// 旧头部强制布局入口：头部已撤，现仅重算模块层（照片墙／地图行宽度跟随列宽）。
    /// 保留签名：renderModules／applyStatsSnapshot 等既有调用点不动。
    private func layoutHeaderForced(widthValue: CGFloat) {
        refreshFooter()
    }


    // MARK: - 模块刷新与重载

    /// 自动重试一次的门：离线不追试（重试必败）；用户不存在（404）与已取消
    /// 也不追试；其余失败（5xx／超时／解码等）可追试一次。重试是静默的——
    /// 不新增任何加载态，只复用现有的骨架屏／下拉头／重试行加载态。
    private func shouldAutoRetryLoad(error: APIError) -> Bool {
        if error.isOffline { return false }
        if case .notFound = error { return false }
        if case .cancelled = error { return false }
        return true
    }


    /// 同 tab 连点刷新在途锁：模块重试在途时，重拍刷新一律不重复触发。
    var isRefreshingForRetap: Bool {
        modulesRetrying
    }

    /// 开发者模式变化：日期 / 假日记改动走整页重拉（模块按新假日重算）；
    /// 那年今日 / 过去的自己预览只重渲染模块；字号只重渲染模块（字号在 configure 时重算）。
    @objc private func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        switch kind {
        case "account", "date", "fakeEntries":
            reloadProfile()
        case "preview":
            renderThisDay(visible: modulesCorpus)
            renderPastSelf(visible: pastSelfVisibleEntries())
        case "font":
            renderModules()
            renderThisDay(visible: modulesCorpus)
            renderPastSelf(visible: pastSelfVisibleEntries())
        default:
            break
        }
    }

    /// 收尾跨页同步：详情/时间线/回收站改动后刷新本页（模块语料，与初次加载同路径）。
    func reloadProfile() {
        loadStatsSnapshot()
        scheduleModulesRefresh()
    }


    /// 116 数据填入动效：文案／数字变化时只淡入该 label 本身（alpha 0→1、
    /// 0.26s，不动 transform、不动布局、不重建节点、不弹一下）；同值不赋值
    /// 不重播；减动效或未进窗口时直设终值。顶栏／sticky 名字为镜像同步，
    /// 不走本函数（sticky 名有自己的滚动淡入逻辑，重复动画会冲突）。

    /// 116 数据填入动效（容器版）：分区首次出现时只淡入容器本身（alpha，
    /// 不动 transform／布局）；已可见时不重播。回应墙已有自己的
    /// 入场动画，不走本函数。
    private func fadeInViewIfAppearing(_ view: UIView, wasHidden: Bool) {
        guard wasHidden, !view.isHidden else { return }
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            view.alpha = 1
            return
        }
        view.alpha = 0
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            view.alpha = 1
        })
    }


    /// 头像加载（含失败回退）：起手先藏重试图标 + 藏首字母（与旧行为一致，
    /// 加载中只露 surface2 底）；bearySetImage 成功时无回调，图标保持隐藏即
    /// “成功后图标消失”；失败时 onFailure 显式恢复首字母并出重试图标。
    /// 层级注意：本文件先加头像视图后加首字母 label，失败时必须显式把
    /// label.isHidden 置回 false，否则 label 仍被加载前的隐藏态盖住。


    /// 邮箱行：1:1 复刻后本人主页也不显示邮箱行（网页个人主页无邮箱行），
    /// 他人同样不显示。统计行恒贴 handle 下 13，不再被邮箱行下推。


    // MARK: - 批 D：个性化模块（签名 / 月历 / 统计 / 那年今日 / 随机漫步 / 年度回顾）
    //
    // 语料策略（防「半截语料撒谎」）：模块不用日记 tab 已加载的分页（那只是前 50 篇），
    // 而是独立走作者 scope 全量分页（limit 50 游标递进，与日记 tab 同游标口径），
    // 全部页到齐才置 modulesCorpusComplete 并渲染；未到齐前模块容器整体隐藏
    // （不画「空白 = 没写那天」这种假空白），失败则保留旧语料。
    // 刷新触发点：scheduleModulesRefresh（首屏／重试／账号切换／
    // 可见性翻转）；点赞 / 回应不改日记语料，不触发。
    // 切账号 / 换目标：modulesProfileId 变化时语料、随机上一次 id、月历月份、展开态全复位。

    private func buildPersonalModuleCards() {
        // —— 写作统计：2×2 数字 + 最常用心情 / 天气行（数字直接排在卡底，
        // 横竖各一根 0.5pt 细线隔开，不再用 surface2 小方块）。
        func makeStatTile(valueLabel: UILabel, keyText: String) -> UIView {
            let tile = UIView()
            tile.translatesAutoresizingMaskIntoConstraints = false
            let stack = UIStackView(arrangedSubviews: [valueLabel, BearyProfilePersonalModulesCard.statKeyLabel(text: keyText)])
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.spacing = 2
            tile.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 12),
                stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -12),
                stack.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -12),
            ])
            return tile
        }
        let statsRowTop = UIStackView(arrangedSubviews: [
            makeStatTile(valueLabel: statsTotalValueLabel, keyText: "总篇数"),
            makeStatTile(valueLabel: statsCharsValueLabel, keyText: NSLocalizedString("profile.stats.total_characters", comment: "")),
        ])
        statsRowTop.axis = .horizontal
        statsRowTop.distribution = .fillEqually
        statsRowTop.spacing = 10
        statsGridRowTop = statsRowTop
        let statsRowBottom = UIStackView(arrangedSubviews: [
            makeStatTile(valueLabel: statsSlotValueLabel, keyText: "最常写时段"),
            makeStatTile(valueLabel: statsStreakValueLabel, keyText: "当前连续写作"),
        ])
        statsRowBottom.axis = .horizontal
        statsRowBottom.distribution = .fillEqually
        statsRowBottom.spacing = 10
        statsGridRowBottom = statsRowBottom
        // 网格分隔线：横线夹在两行之间、竖线居中纵贯整格，均为 0.5pt 细线
        //（BearyColors.line，系统设置式）；数字直接排在卡底（surface1）上。
        let statsHorizontalDivider = UIView()
        statsHorizontalDivider.translatesAutoresizingMaskIntoConstraints = false
        statsHorizontalDivider.backgroundColor = BearyColors.line
        statsHorizontalDivider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        statsGridHorizontalDivider = statsHorizontalDivider
        let statsVerticalDivider = UIView()
        statsVerticalDivider.translatesAutoresizingMaskIntoConstraints = false
        statsVerticalDivider.backgroundColor = BearyColors.line
        statsGridVerticalDivider = statsVerticalDivider
        let statsGridStack = UIStackView(arrangedSubviews: [statsRowTop, statsHorizontalDivider, statsRowBottom])
        statsGridStack.axis = .vertical
        statsGridStack.spacing = 0
        statsGridStack.translatesAutoresizingMaskIntoConstraints = false
        let statsGridContainer = UIView()
        statsGridContainer.translatesAutoresizingMaskIntoConstraints = false
        statsGridContainer.addSubview(statsGridStack)
        statsGridContainer.addSubview(statsVerticalDivider)
        NSLayoutConstraint.activate([
            statsGridStack.topAnchor.constraint(equalTo: statsGridContainer.topAnchor),
            statsGridStack.leadingAnchor.constraint(equalTo: statsGridContainer.leadingAnchor),
            statsGridStack.trailingAnchor.constraint(equalTo: statsGridContainer.trailingAnchor),
            statsGridStack.bottomAnchor.constraint(equalTo: statsGridContainer.bottomAnchor),
            statsVerticalDivider.topAnchor.constraint(equalTo: statsGridContainer.topAnchor),
            statsVerticalDivider.bottomAnchor.constraint(equalTo: statsGridContainer.bottomAnchor),
            statsVerticalDivider.centerXAnchor.constraint(equalTo: statsGridContainer.centerXAnchor),
            statsVerticalDivider.widthAnchor.constraint(equalToConstant: 0.5),
        ])
        statsCard.contentStack.addArrangedSubview(statsGridContainer)
        statsCard.contentStack.addArrangedSubview(statsMoodWeatherLabel)
        statsCard.contentStack.addArrangedSubview(statsWordprintView)
        updateStatsGridLayout()

        // —— 写作热力图：格子 + 月份名/星期名/图例/提示都在视图内；点某天走 onOpenTimelineDay 到时间线该日。
        heatmapView.onSelectDay = { [weak self] dayKey in self?.onOpenTimelineDay?(dayKey) }

        // —— 那年今日：内容栈（点按进主显篇）+ 展开钮 + 同年多篇列表（展开钮在内容栈外，
        // 避免手势与按钮双触发）。
        thisDayContentStack.addArrangedSubview(thisDayMetaLabel)
        thisDayContentStack.addArrangedSubview(thisDayTitleLabel)
        thisDayContentStack.addArrangedSubview(thisDayBodyLabel)
        let thisDayTap = UITapGestureRecognizer(target: self, action: #selector(thisDayContentTapped))
        thisDayContentStack.addGestureRecognizer(thisDayTap)
        thisDayContentStack.bearyAddRowPressFeedback()
        thisDayCard.contentStack.addArrangedSubview(thisDayContentStack)
        thisDayCard.contentStack.addArrangedSubview(thisDayTagsScrollView)
        thisDayCard.contentStack.addArrangedSubview(thisDayExpandButton)
        thisDayCard.contentStack.addArrangedSubview(thisDayExpandStack)
        // —— 过去的自己对话（卡内留话区；仅本人渲染，见 renderPastSelf）：
        // 入口行 + 输入区 + 已留话态 + 送达提示，四态互斥，由 renderPastSelf 开关。
        pastSelfEntryRow.addArrangedSubview(pastSelfEntryIconView)
        pastSelfEntryRow.addArrangedSubview(pastSelfEntryButton)
        pastSelfComposeButtonsRow.addArrangedSubview(pastSelfComposeSubmitButton)
        pastSelfComposeButtonsRow.addArrangedSubview(pastSelfComposeCancelButton)
        pastSelfComposeSection.addArrangedSubview(pastSelfComposeView)
        pastSelfComposeSection.addArrangedSubview(pastSelfComposeHintLabel)
        pastSelfComposeSection.addArrangedSubview(pastSelfComposeButtonsRow)
        pastSelfWaitingStatusRow.addArrangedSubview(pastSelfWaitingStatusIconView)
        pastSelfWaitingStatusRow.addArrangedSubview(pastSelfWaitingStatusLabel)
        pastSelfWaitingSection.addArrangedSubview(pastSelfWaitingStatusRow)
        pastSelfWaitingSection.addArrangedSubview(pastSelfSyncPendingLabel)
        pastSelfWaitingSection.addArrangedSubview(pastSelfSyncRetryButton)
        pastSelfWaitingSection.addArrangedSubview(pastSelfWaitingBodyLabel)
        pastSelfWaitingSection.addArrangedSubview(pastSelfRevokeButton)
        pastSelfThisDaySection.addArrangedSubview(pastSelfEntryRow)
        pastSelfThisDaySection.addArrangedSubview(pastSelfComposeSection)
        pastSelfThisDaySection.addArrangedSubview(pastSelfWaitingSection)
        pastSelfThisDaySection.addArrangedSubview(pastSelfDueNoteLabel)
        thisDayCard.contentStack.addArrangedSubview(pastSelfThisDaySection)
        NSLayoutConstraint.activate([
            pastSelfComposeSubmitButton.heightAnchor.constraint(equalToConstant: 44),
            pastSelfComposeCancelButton.heightAnchor.constraint(equalToConstant: 44),
            pastSelfRevokeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        pastSelfComposeView.onTextChange = { [weak self] text in
            self?.pastSelfThisDayDraft = text
        }

        // —— 过去的自己对话（送达卡；模块栈顶，见 renderPastSelfDelivery）。
        pastSelfDeliveryCard.contentStack.addArrangedSubview(pastSelfDeliveryStack)
        NSLayoutConstraint.activate([
            thisDayExpandButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])

        // —— 随机漫步：内容栈（点按进抽到的篇）+ 换一篇按钮（只换卡片不跳转）。
        randomContentStack.addArrangedSubview(randomMetaLabel)
        randomContentStack.addArrangedSubview(randomTitleLabel)
        randomContentStack.addArrangedSubview(randomBodyLabel)
        let randomTap = UITapGestureRecognizer(target: self, action: #selector(randomContentTapped))
        randomContentStack.addGestureRecognizer(randomTap)
        randomContentStack.bearyAddRowPressFeedback()
        randomCard.contentStack.addArrangedSubview(randomContentStack)
        randomCard.contentStack.addArrangedSubview(randomTagsScrollView)
        randomCard.contentStack.addArrangedSubview(randomShuffleButton)
        NSLayoutConstraint.activate([
            randomShuffleButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        // —— 年度回顾入口：当年累计行 + 进入年报最小版的钮。
        yearCard.contentStack.addArrangedSubview(yearSummaryLabel)
        yearCard.contentStack.addArrangedSubview(yearOpenButton)
        NSLayoutConstraint.activate([
            yearOpenButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])

        modulesStack.addArrangedSubview(pastSelfDeliveryCard)
        modulesStack.addArrangedSubview(heatmapView)
        modulesStack.addArrangedSubview(statsCard)
        modulesStack.addArrangedSubview(thisDayCard)
        modulesStack.addArrangedSubview(randomCard)
        modulesStack.addArrangedSubview(yearCard)
        modulesStack.addArrangedSubview(modulesRetryRow)
    }

    /// 超大字号单列：辅助功能字号档（accessibility sizes）下 2×2 网格改单列，
    /// 每格全宽、上下排布；常规字号档恢复两行 fillEqually。信息顺序（总篇数／
    /// 总字符数／最常写时段／当前连续写作）一字不动；单列时竖分隔线隐藏、横线
    /// 仍隔开上下两组。本函数只改两行 stack 的 axis / distribution 与分隔线显隐。
    /// 字号档变化时由 traitCollectionDidChange 复核（见该函数内调用）。
    private func updateStatsGridLayout() {
        guard let top = statsGridRowTop, let bottom = statsGridRowBottom else { return }
        let singleColumn = traitCollection.preferredContentSizeCategory >= .accessibilityMedium
        for row in [top, bottom] {
            row.axis = singleColumn ? .vertical : .horizontal
            // 纵向时不用 fillEqually：各格按内容定高，字大换行不被等高裁掉。
            row.distribution = singleColumn ? .fill : .fillEqually
        }
        // 单列时竖线无意义（格子上下排布），隐藏；横线仍隔开上下两组。
        statsGridVerticalDivider?.isHidden = singleColumn
        statsGridHorizontalDivider?.isHidden = false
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
    private static var beijingCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return calendar
    }

    /// r17-C7：北京时间日期串（yyyy-MM-dd）——快照存它，跨日失效凭它比对。
    private static func beijingDateString(from date: Date) -> String {
        let parts = beijingCalendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// 查看设备时区日期串（yyyy-MM-dd，.current）——那年今日锚点与快照
    /// 失效走它（日记时区 v20 §二）；写作统计与 streak 仍走北京时间串。
    private static func deviceDateString(from date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private func scheduleModulesRefresh() {
        // 本页只显本人模块：语料按当前登录账号拉作者 scope 全量分页。
        guard let profileId = viewerUserIdValue else { return }
        // 14：本轮加载中（含首次加载）置加载旗，加载行据此显“加载中…”；
        // 完成 / 失败时 loadModulesPage 各分支复位。renderModules 未到齐
        // 分支据此先显容器＋加载行，不整组隐藏。
        modulesRetrying = true
        if modulesProfileId != profileId {
            // 切账号 / 换目标：语料、随机上一次 id、展开态全复位，
            // 旧目标的随机卡绝不带到新目标首帧。113：失败态一并复位。
            modulesProfileId = profileId
            modulesCorpus = []
            modulesCorpusComplete = false
            modulesCorpusPartial = false
            modulesLoadFailed = false
            // 14：新目标加载紧随其后即开始，加载旗保持 true（不复位为 false），
            // 下方 renderModules 的未到齐分支才显“加载中…”而非失败文案。
            modulesRetrying = true
            currentWalkEntry = nil
            lastWalkId = nil
            thisDayExpanded = false
            pastSelfComposingThisDay = false
            pastSelfThisDayDraft = ""
            pastSelfReplyingChainId = nil
            pastSelfReplyDrafts = [:]
            pastSelfKnownDeliveredIds = []
            pastSelfDeliveredChainIds = []
            renderModules()
        }
        modulesGeneration += 1
        loadModulesPage(before: nil, beforeId: nil, accumulated: [], seenIds: [], generation: modulesGeneration)
        // 新一轮 06：缓存快照先显——网络已先踢出（不被读盘拖慢），本地已同步
        // 日记随后在后台读到、屏上无语料时先画模块，后台网络核对。只在当前
        // 无任何语料可显时读（同目标刷新时旧全量语料仍在屏上，不必再读快照）。
        showModulesCacheSnapshotIfNeeded(generation: modulesGeneration, profileId: profileId)
    }

    /// 新一轮 06：读本地已同步日记快照（BearyEntrySyncStore 全量日文件），
    /// 首次进个人页且屏上无语料时先画模块。快照以最近一次完整同步为准
    /// （C3 门控：不认半截盘，不完整时不返回）；可能滞后于服务端，置部分态、
    /// 重试行明示未完整；网络全量到齐后替换。读盘走后台，落地时凭代次 /
    /// 目标 / 未到齐三重守卫，网络已到齐时快照直接丢弃；网络先失败时快照仍可显
    /// （失败分支继续渲染它＋重试行）。
    private func showModulesCacheSnapshotIfNeeded(generation: Int, profileId: Int) {
        guard modulesCorpus.isEmpty else { return }
        guard let accountId = SessionManager.shared.currentUser?.id, accountId == profileId else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let snapshot = BearyEntrySyncStore.loadAllEntries(accountId: accountId) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      profileId == strongSelf.modulesProfileId,
                      !strongSelf.modulesCorpusComplete,
                      !snapshot.isEmpty else { return }
                strongSelf.modulesCorpus = snapshot
                BearyDiaryPin.noteEntries(snapshot)
                strongSelf.modulesCorpusPartial = true
                strongSelf.renderModules()
            }
        }
    }

    private func loadModulesPage(before: Int?, beforeId: String?, accumulated: [Entry], seenIds: Set<String>, generation: Int) {
        guard let profileId = modulesProfileId, generation == modulesGeneration else { return }
        BearyAPI.shared.fetchEntries(scope: .author(profileId), limit: 50, before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      profileId == strongSelf.modulesProfileId else { return }
                switch result {
                case .success(let listValue):
                    let fresh = listValue.entries ?? []
                    // 11：seenIds 跨页复用，不再每页从头重建全量集合；
                    // 与 accumulated 同步维护（只进新页条目），代次守卫不动。
                    var seenIds = seenIds
                    var merged = accumulated
                    for entry in fresh {
                        if let id = entry.id, !seenIds.contains(id) {
                            seenIds.insert(id)
                            merged.append(entry)
                        }
                    }
                    if fresh.count < 50 {
                        // 末页（不足 50 即无更多）：语料到齐才渲染，半截不画。
                        strongSelf.modulesCorpus = merged
                        BearyDiaryPin.noteEntries(merged)
                        strongSelf.modulesCorpusComplete = true
                        strongSelf.modulesCorpusPartial = false
                        strongSelf.modulesLoadFailed = false
                        strongSelf.modulesRetrying = false
                        strongSelf.modulesAutoRetryUsed = false
                        strongSelf.renderModules()
                        // r17-C7：确认到尾才覆盖快照（失败/部分语料分支不调）。
                        strongSelf.saveStatsSnapshotIfNeeded(entries: merged)
                        strongSelf.pastSelfSyncFromServer(generation: generation)
                    } else if let last = fresh.last, let lastCreatedAt = last.createdAt, let lastId = last.id {
                        strongSelf.loadModulesPage(before: lastCreatedAt, beforeId: lastId, accumulated: merged, seenIds: seenIds, generation: generation)
                    } else {
                        // 新一轮 06：末页游标缺失——不再静默标“已完整”：已加载
                        // 的页只是“部分语料”，置部分态、渲染已有卡＋重试行明示
                        // 未完整（文案沿用 #923「只加载了部分日记，请重试」），
                        // 不冒充全量聚合；游标缺失本身仍是服务端异常形态。
                        strongSelf.modulesCorpus = merged
                        BearyDiaryPin.noteEntries(merged)
                        strongSelf.modulesCorpusComplete = false
                        strongSelf.modulesCorpusPartial = true
                        strongSelf.modulesLoadFailed = false
                        strongSelf.modulesRetrying = false
                        strongSelf.modulesAutoRetryUsed = false
                        strongSelf.renderModules()
                        // r17-C7：本分支是部分语料，不覆盖快照——快照只认上一次
                        // 到齐的聚合（见 saveStatsSnapshotIfNeeded），半截聚合不写回。
                        strongSelf.pastSelfSyncFromServer(generation: generation)
                    }
                case .failure(let error):
                    // 113：失败不再静默全灭——本轮已拉到的页进语料（旧全量语料在
                    // accumulated 为空时原样保留），置失败旗并渲染：已有语料照常显
                    // + 重试行，从未拉到页时只显重试行；重试行由 renderModules 管显隐。
                    strongSelf.modulesRetrying = false
                    strongSelf.modulesLoadFailed = true
                    strongSelf.modulesCorpusPartial = false
                    if !accumulated.isEmpty {
                        strongSelf.modulesCorpus = accumulated
                        BearyDiaryPin.noteEntries(accumulated)
                    }
                    strongSelf.modulesCorpusComplete = false
                    // 自动重试一次（模块语料）：错误可追试时静默重拉一轮（与点按
                    // 重试同路径）；离线不追试。失败行照常渲染——重试在途时显
                    // “加载中…”、重试钮禁用；再失败则停在失败行等点按。
                    if !strongSelf.modulesAutoRetryUsed, strongSelf.shouldAutoRetryLoad(error: error) {
                        strongSelf.modulesAutoRetryUsed = true
                        strongSelf.scheduleModulesRefresh()
                    }
                    strongSelf.renderModules()
                }
            }
        }
    }

    // MARK: 批 D —— 模块渲染

    private func renderModules() {
        if modulesLoadFailed || modulesCorpusPartial {
            // 113 失败态 / 新一轮 06 部分态：已有语料（本轮已拉页、旧全量、
            // 缓存快照、游标缺失截断）照常渲染各卡 + 重试行；从未拉到页时
            // 各卡全藏、只留重试行——不再整组静默消失。部分语料下的统计等
            // 数字是“已加载部分”的聚合，重试行文案明示未完整，不冒充全量
            // （旧“半截不画”是防撒谎，现以明示替代隐藏）。加载中时重试行
            // 显“加载中…”、钮禁用；停稳后显“只加载了部分日记，请重试”。
            // r17-C7：从未拉到页但有快照时快照卡继续显（数字是上次的，文案标明），
            // 不清空；部分语料到齐时新聚合覆盖快照（见下）。
            if modulesCorpus.isEmpty {
                if !showingCachedStats {
                    for card in [pastSelfDeliveryCard, heatmapView, statsCard, thisDayCard, randomCard, yearCard] {
                        card.isHidden = true
                    }
                }
            } else {
                showingCachedStats = false
                cachedStatsSnapshot = nil
                let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
                renderHeatmap(visible: visible)
                renderStats(visible: visible)
                renderThisDay(visible: visible)
                renderPastSelf(visible: visible)
                renderRandom(visible: visible)
                renderYear(visible: visible)
            }
            updateModulesRetryRow()
            modulesRetryRow.isHidden = false
            // 失败态容器恒显：有语料时装各卡 + 重试行，无语料时只装重试行。
            let modulesWasHidden = modulesContainer.isHidden
            modulesContainer.isHidden = false
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 {
                layoutHeaderForced(widthValue: headerWidthValue)
            }
            refreshFooter()
            // 淡入须在 refreshFooter 把容器接进脚部之后（此前容器未进窗口，
            // window 守卫会直接置终值、播不出动画）。
            fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
            return
        }
        modulesRetryRow.isHidden = true
        guard modulesCorpusComplete else {
            // 14：首次加载先显容器＋加载行，不整组隐藏；各卡无数据仍藏，
            // 只留加载行占位。半截统计不画——数字只在语料到齐后填。
            // 模块组无独立组标题行，各卡标题随数据到齐一起出现，不画空卡。
            for card in [pastSelfDeliveryCard, statsCard, thisDayCard, randomCard, yearCard] {
                card.isHidden = true
            }
            updateModulesRetryRow()
            modulesRetryRow.isHidden = false
            let modulesWasHidden = modulesContainer.isHidden
            modulesContainer.isHidden = false
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 {
                layoutHeaderForced(widthValue: headerWidthValue)
            }
            refreshFooter()
            fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
            return
        }
        // r17-C7：新语料到齐，快照使命结束；记下今日北京时间日期供跨日比对。
        showingCachedStats = false
        cachedStatsSnapshot = nil
        lastBeijingDateRendered = Self.beijingDateString(from: Date())
        lastDeviceDateRendered = Self.deviceDateString(from: Date())
        let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        renderHeatmap(visible: visible)
        renderStats(visible: visible)
        renderThisDay(visible: visible)
        renderPastSelf(visible: visible)
        renderRandom(visible: visible)
        renderYear(visible: visible)
        let anyVisible = [pastSelfDeliveryCard, heatmapView, statsCard, thisDayCard, randomCard, yearCard].contains { !$0.isHidden }
        let modulesWasHidden = modulesContainer.isHidden
        modulesContainer.isHidden = !anyVisible
        modulesHeightConstraint.isActive = !anyVisible
        if headerWidthValue > 0 {
            layoutHeaderForced(widthValue: headerWidthValue)
        }
        // 模块组住在脚部（不在 header）：显隐变化时脚部也要重算，
        // 否则语料到齐后模块仍不出现在表格行下方。refreshFooter
        // 不回调 renderModules，无递归。
        refreshFooter()
        // 116：模块组语料到齐首次出现时只淡入容器（须在 refreshFooter
        // 接进脚部之后播，否则容器未进窗口、播不出）；已有卡片内容
        // 变化时各卡只改文案，不重播本动画（wasHidden 守卫）。
        fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
    }

    /// 113 失败重试行文案与钮态：加载中显加载态、钮禁用；失败显重试。
    /// 部分语料文案明示“未完整”，不冒充全量聚合。
    private func updateModulesRetryRow() {
        if modulesRetrying {
            modulesRetryLabel.text = BearyRepeatedCopy.loading
            modulesRetryButton.isEnabled = false
        } else if modulesCorpus.isEmpty {
            // r17-C7：有旧结果且刷新失败时标“显示的是上次的数据”，不清空；
            // 无快照时才显加载失败。
            modulesRetryLabel.text = showingCachedStats ? NSLocalizedString("common.showing_previous_content", comment: "") : NSLocalizedString("profile.modules.load_failed_retry", comment: "")
            modulesRetryButton.isEnabled = true
        } else {
            modulesRetryLabel.text = NSLocalizedString("common.partially_loaded", comment: "")
            modulesRetryButton.isEnabled = true
        }
    }

    @objc private func modulesRetryTapped() {
        guard !modulesRetrying else { return }
        modulesRetrying = true
        updateModulesRetryRow()
        scheduleModulesRefresh()
    }

    /// 2026-11-21 日期完全本地化：中文沿用既有插值，非中文走共享 helper。
    private func personalDateString(timestampMs: Int?) -> String {
        guard let timestampMs = timestampMs else { return "" }
        let date = Date(millisecondsSince1970: timestampMs)
        if !BearyLocalizedDate.isChinese {
            return BearyLocalizedDate.yearMonthDayString(from: date)
        }
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return "\(year) 年 \(month) 月 \(day) 日"
    }

    /// 正文摘要的 attributed 版：先全文渲染成 attributed（记号变单个附件格），
    /// 再按字素簇取前 limit 字——不要先对原文截断再渲染，记号会被切一半。
    /// 超限补 "…"，与原 personalExcerpt 口径一致。
    private func personalExcerptAttributed(entry: Entry, limit: Int, font: UIFont) -> NSAttributedString {
        let content = (entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return NSAttributedString(string: "") }
        let rendered = BearyText.inlineAttributedText(from: content, font: font, color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        guard rendered.string.count > limit else { return rendered }
        let prefixLength = rendered.string.prefix(limit).utf16.count
        let result = NSMutableAttributedString(attributedString: rendered.attributedSubstring(from: NSRange(location: 0, length: prefixLength)))
        result.append(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: BearyColors.ink]))
        return result
    }

    /// 行文案回退的 attributed 版（非标题行）：那年今日展开列表行、去年的对话
    /// 原篇栏在正文为空时仍需一句行文案才可点/可读，故空标题时退正文摘要；
    /// 109：无标题又无正文时返回空串（行只剩日期/副文案可读，不编造文案）。
    private func personalTitleAttributed(entry: Entry, font: UIFont) -> NSAttributedString {
        if let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return BearyText.inlineAttributedText(from: title, font: font, color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        }
        return personalExcerptAttributed(entry: entry, limit: 40, font: font)
    }

    // MARK: 批 D —— 写作统计

    private func renderStats(visible: [Entry]) {
        // 08：统计改后台算 + 按账号＋可见语料版本缓存（writingStatsAsync，
        // 与 wordprintAsync 同款口径）；同步 writingStats() 一字不动。
        // 缓存命中时同步回调，本次渲染内回填、无闪烁；未命中时先藏卡（不留
        // 空数字卡），后台算完回主线程一次性呈现。代次号丢弃过期回调。
        statsRequest += 1
        let request = statsRequest
        let accountKey = "profile:\(viewerUserIdValue ?? -1)"
        // 未命中时先藏卡（不留空数字卡 / 旧数字卡），回填时再显；缓存命中时
        // 下方同步回填立即恢复显隐，同一调用内无可见变化。
        statsCard.isHidden = true
        // 缓存命中时 completion 在本调用内同步执行（此时 renderModules 尚未
        // 算容器显隐，容器复核须留给它）；未命中时 completion 在 renderStats
        // 返回后才执行，容器显隐由回填侧复核。callReturned 即区分二者：
        // 同步命中读到 false，异步回填读到 true。
        var callReturned = false
        BearyProfilePersonalLogic.writingStatsAsync(
            accountKey: accountKey,
            entries: visible,
            isOwn: isOwnProfile,
            // 2026-11-14：连续天数按北京时间自然日算——此前传 .current（设备时区），
            // 与服务端 /beary/api/calendar 及全站 BearyBeijingDay（GMT+8）口径不一致，
            // 设备时区≠北京时，同一天的归属会错位，统计卡数字与网页时间线对不上。
            calendar: Self.beijingCalendar
        ) { [weak self] stats in
            guard let self = self, self.statsRequest == request else { return }
            self.applyWritingStats(stats, visible: visible, syncContainerVisibility: callReturned)
        }
        callReturned = true
    }

    /// 写作统计回填：填数、心情／天气行、VoiceOver 读出文案与词汇指纹。
    /// syncContainerVisibility 只在异步回填时为真（见 renderStats 内说明）。
    private func applyWritingStats(_ stats: BearyProfilePersonalLogic.WritingStats, visible: [Entry], syncContainerVisibility: Bool) {
        guard stats.total > 0 else {
            statsCard.isHidden = true
            statsWordprintYear = nil
            if syncContainerVisibility {
                syncModulesContainerVisibilityAfterAsyncStats()
            }
            return
        }
        applyStatsLabels(stats)
        // 紧凑版词汇指纹：当年 top 4；当年无词条目时取最近有词条目的年，
        // 年份由词视图标题行明示；当年有篇但无可计词时整节隐藏，不留空标题。
        // 口径与年报首屏同源：visible 已过滤，wordprint 内部再过滤一次。
        // 不在此处同步算（指纹遍历与 NLTokenizer 逐篇分词会卡住个人页渲染）：
        // 先藏旧词——旧年 / 旧号的词绝不在新年份名下多留一帧；命中与未命中
        // 一律后台算完回主线程一次性呈现。
        let currentYear = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let availableYears = BearyProfilePersonalLogic.availableYears(entries: visible, isOwn: isOwnProfile, calendar: BearyBeijingDay.deviceCalendar)
        let resolvedYear = availableYears.contains(currentYear) ? currentYear : availableYears.first
        statsWordprintYear = resolvedYear
        statsWordprintView.isHidden = true
        if let resolvedYear = resolvedYear {
            statsWordprintRequest += 1
            let request = statsWordprintRequest
            let accountKey = "profile:\(viewerUserIdValue ?? -1)"
            BearyProfilePersonalLogic.wordprintAsync(
                accountKey: accountKey,
                entries: visible,
                year: resolvedYear,
                isOwn: isOwnProfile,
                calendar: BearyBeijingDay.deviceCalendar
            ) { [weak self] wordprintValue in
                guard let self = self,
                      self.statsWordprintRequest == request,
                      self.statsWordprintYear == wordprintValue.year else { return }
                if wordprintValue.items.isEmpty {
                    self.statsWordprintView.isHidden = true
                } else {
                    self.statsWordprintView.isHidden = false
                    self.statsWordprintView.configure(with: wordprintValue)
                    // 词行在脚部容器内：脚部高度在 renderModules 末尾已按
                    // 无词行定死，词到后须重算脚部，否则新行被裁掉。
                    // refreshFooter 不回调 renderModules，无递归。
                    self.refreshFooter()
                }
            }
        }
        if syncContainerVisibility {
            syncModulesContainerVisibilityAfterAsyncStats()
        }
    }

    /// 异步统计回填后复核脚部容器显隐：回填可能翻转统计卡显隐（未命中时
    /// 先藏卡、算完再显；语料清空时反向塌掉），而 renderModules 只在同步
    /// 渲染时算过一次容器显隐。失败态容器恒显（重试行所在），不动。
    /// 同步回填（缓存命中）不走本函数，容器由 renderModules 统一算。
    private func syncModulesContainerVisibilityAfterAsyncStats() {
        guard !modulesLoadFailed else { return }
        let anyVisible = [pastSelfDeliveryCard, statsCard, thisDayCard, randomCard, yearCard].contains { !$0.isHidden }
        if anyVisible, modulesContainer.isHidden {
            modulesContainer.isHidden = false
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 {
                layoutHeaderForced(widthValue: headerWidthValue)
            }
            refreshFooter()
            fadeInViewIfAppearing(modulesContainer, wasHidden: true)
        } else if !anyVisible, !modulesContainer.isHidden {
            modulesContainer.isHidden = true
            modulesHeightConstraint.isActive = true
            refreshFooter()
        } else {
            // 卡内行显隐可能变（心情／天气行出现／消失），脚部高度重算一次。
            refreshFooter()
        }
    }

    /// 写作热力图：与写作统计卡同一口径——只算可见篇；无篇时整模块隐藏。
    /// 部分语料（失败态）下按已加载部分画，重试行明示未完整，不冒充全量。
    private func renderHeatmap(visible: [Entry]) {
        guard !visible.isEmpty else {
            heatmapView.isHidden = true
            return
        }
        heatmapView.isHidden = false
        heatmapView.configure(entries: visible)
    }

    /// 统计数字 label 赋值（新语料 renderStats 与快照 renderStatsFromSnapshot 共用；
    /// 词行不在内：词行须等新语料重算，快照不带词表）。
    private func applyStatsLabels(_ stats: BearyProfilePersonalLogic.WritingStats) {
        statsCard.isHidden = false
        statsTotalValueLabel.text = "\(stats.total) 篇"
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let charsText = formatter.string(from: NSNumber(value: stats.totalChars)) ?? "\(stats.totalChars)"
        statsCharsValueLabel.text = charsText
        if let slot = stats.bestSlotStartHour {
            statsSlotValueLabel.text = String(format: "%02d:00–%02d:00", slot, slot + 2)
        } else {
            statsSlotValueLabel.text = "—"
        }
        statsStreakValueLabel.text = "连续 \(stats.currentStreakDays) 天"
        var parts: [String] = []
        if let moodKey = stats.topMoodKey, let moodName = BearyText.moodNames[moodKey] {
            parts.append("最常用心情：\(moodName)")
        }
        if let weatherKey = stats.topWeatherKey, let weatherName = BearyText.weatherNames[weatherKey] {
            parts.append("最常用天气：\(weatherName)")
        }
        if parts.isEmpty {
            statsMoodWeatherLabel.isHidden = true
        } else {
            statsMoodWeatherLabel.isHidden = false
            statsMoodWeatherLabel.text = parts.joined(separator: " · ")
        }
    }

    // MARK: 年度回顾入口（只本人可见）

    @discardableResult
    private func openYearReview() -> Bool {
        let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard !visible.isEmpty else { return false }
        let currentYear = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let availableYears = BearyProfilePersonalLogic.availableYears(entries: visible, isOwn: isOwnProfile, calendar: BearyBeijingDay.deviceCalendar)
        guard let resolvedYear = availableYears.contains(currentYear) ? currentYear : availableYears.first else { return false }
        guard presentedViewController == nil else { return false }
        // 精美版年报是 Plus 门（2026-11-26 Li 定）：1.0 上线期默认非 Plus，
        // 点按只弹 coming-soon toast；Plus 上线后非 Plus 进最小版（基础数据人人可见）。
        guard BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: { [weak self] in
            guard let self = self else { return }
            let basic = BearyYearReviewViewController(year: resolvedYear, allEntries: visible, isOwn: self.isOwnProfile)
            basic.modalPresentationStyle = .pageSheet
            self.present(basic, animated: BearyMotion.animated(true), completion: nil)
        }) else { return false }
        let sheet = BearyYearReviewFancyViewController(year: resolvedYear, allEntries: visible, isOwn: isOwnProfile)
        sheet.onOpenEntry = { [weak self] entry in self?.onOpenEntry?(entry) }
        sheet.modalPresentationStyle = .pageSheet
        present(sheet, animated: BearyMotion.animated(true), completion: nil)
        return true
    }

    // MARK: 批 D —— 那年今日

    @objc private func thisDayContentTapped() {
        guard let entry = thisDayMainEntry else { return }
        onOpenEntry?(entry)
    }

    @objc private func thisDayExpandTapped() {
        thisDayExpanded.toggle()
        thisDayExpandStack.isHidden = !thisDayExpanded
        thisDayExpandButton.setTitle(thisDayExpanded ? "收起" : thisDayExpandCollapsedTitle, for: .normal)
        thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
        // 01：展开 / 收起改的是脚部容器内的卡片高度，只调 layoutHeaderForced
        // （只重算表头）脚部高度钉住旧值——走 pastSelfRefreshLayout 一并
        // 重算表头与脚部（内含输入焦点保护）。
        pastSelfRefreshLayout()
    }

    @objc private func thisDayEntryTapped(_ sender: UIButton) {
        guard let entryId = sender.accessibilityIdentifier, !entryId.isEmpty else { return }
        // r17-C7：语料未到齐时展开行指向快照条目，回落快照里找。
        guard let entry = modulesCorpus.first(where: { $0.id == entryId })
            ?? cachedStatsSnapshot?.thisDayEntries.first(where: { $0.id == entryId }) else { return }
        onOpenEntry?(entry)
    }

    /// 那年今日展开列表行内联 GIF 布局后刷新：建行时行宽为 0、attach
    /// 内部 update 直接短路；展开只改显隐不重建行，故每次布局落位后
    /// 在此逐行 update 贴图（签名未变时内部短路，不重算；无 GIF 的行
    /// 是空操作；栈收起时行宽为 0，update 内部清掉、不贴图）。
    private func refreshThisDayRowGIFs() {
        guard !thisDayRowGIFOverlays.isEmpty else { return }
        for overlay in thisDayRowGIFOverlays.values { overlay.update() }
    }

    private func renderThisDay(visible: [Entry]) {
        // 日记时区（2026-11-21 v20 §二）：“今天”按查看设备时区，条目月日按各篇自身时区。
        renderThisDayWithEntries(visible: visible, today: Date(), calendar: BearyBeijingDay.deviceCalendar)
    }

    /// 那年今天渲染体：today/calendar 由调用方定——新语料与快照都走查看设备时区。
    private func renderThisDayWithEntries(visible: [Entry], today: Date, calendar: Calendar) {
        // 语料为 0 时整卡隐藏；语料非空但往年今天没写时显示解释性空态（预览定版），
        // 不编造、不拿别的日子顶替。
        guard !visible.isEmpty else {
            thisDayCard.isHidden = true
            thisDayMainEntry = nil
            return
        }
        thisDayCard.isHidden = false
        // 开发者模式时间旅行（仅内存）：标题月日与历史查询都跟假日；
        // 写路径（留话 createdAtMs）保持真实，不读这里。
        let fakeToday = BearyDevPreviewState.fakeTodayDate()
        // r25-43：用调用方传入的 today/calendar（北京时间），不用 Calendar.current；
        // 开发者模式假日仍优先，只改时区口径、不改假日语义。
        let effectiveToday = fakeToday ?? today
        let todayParts = calendar.dateComponents([.month, .day], from: effectiveToday)
        guard let month = todayParts.month, let day = todayParts.day else {
            thisDayCard.isHidden = true
            return
        }
        // 年份解释：同月同日往年全量按年分组（旧口径只取最近一年、
        // 更早年份算出后即丢，见 thisDayHistoryByYear）；主显仍取最近一年
        // 首篇，展开态按年列出各年份。时区跟本函数既有三处同口径走 calendar
        // 形参（#1794 已合，合入变基时一并换过）。
        // r25-43：today 用调用方传入的 effectiveToday（北京时间假日优先），不用 Date() 现时。
        var grouped = BearyProfilePersonalLogic.thisDayHistoryByYear(entries: visible, today: effectiveToday, calendar: calendar)
        // 开发者模式假数据预览（仅内存）：往年今天无日记时也亮一张假卡；
        // 假篇 id 带 dev- 前缀，点按进详情会被拦截、留话入口同样拦截。
        // 假卡同样进分组，展开行与年份解释与真卡同口径。
        if grouped.isEmpty && BearyDevPreviewState.pastDayPreview {
            let fakeYear = (calendar.component(.year, from: effectiveToday)) - 1
            let fakeEntry = BearyDeveloperMode.shared.makeFakePastDayEntry(fakeYear: fakeYear, month: month, day: day)
            grouped = [BearyProfilePersonalLogic.ThisDayHistory(year: fakeYear, entries: [fakeEntry])]
        }
        let history = grouped.first
        // 往年（< 今年）有日记的年份：复用 availableYears（年度回顾同源），
        // 只取今年之前的年份；当年不算「往年」。分组里已有的年份一定在
        // 其中（同语料同口径），并集是防御占位符等边缘情形。
        let todayYear = calendar.component(.year, from: fakeToday ?? Date())
        var yearsToShow = BearyProfilePersonalLogic.availableYears(entries: visible, isOwn: isOwnProfile, calendar: calendar).filter { $0 < todayYear }
        for year in grouped.map(\.year) where !yearsToShow.contains(year) {
            yearsToShow.append(year)
        }
        yearsToShow.sort(by: >)
        let groupedByYear = Dictionary(uniqueKeysWithValues: grouped.map { ($0.year, $0.entries) })
        for arrangedView in thisDayExpandStack.arrangedSubviews {
            thisDayExpandStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }
        // 内联 GIF：展开栈重建时旧行连同 overlay 一起清掉（停播、摘图层），
        // 登记清空；新行建行时再登记。
        for overlay in thisDayRowGIFOverlays.values { overlay.clear() }
        thisDayRowGIFOverlays = [:]
        thisDayExpandStack.isHidden = true
        thisDayExpandButton.isHidden = true
        guard let history = history, let main = history.entries.first else {
            thisDayMainEntry = nil
            // 部分语料下的「没有」断言不可信：往年同日篇可能还在未拉到的
            // 页里——半截不画，藏卡（容器级重试行仍明示未完整），不写
            // 「往年今天还没有日记。」；语料到齐才断言没有。
            if !modulesCorpusComplete {
                thisDayCard.isHidden = true
                return
            }
            thisDayMetaLabel.isHidden = true
            thisDayTitleLabel.isHidden = true
            thisDayBodyLabel.isHidden = false
            thisDayBodyLabel.textAlignment = .center
            thisDayBodyLabel.textColor = BearyColors.gray
            thisDayBodyLabel.text = "往年今天还没有日记。"
            // 空态无主显篇：标签行藏起，不留旧篇标签。
            refreshModuleTagsRow(scrollView: thisDayTagsScrollView, stack: thisDayTagsStack, heightConstraint: thisDayTagsHeightConstraint, tags: nil)
            // 语料到齐：展开态列出已检查过的往年，各标「这一年没有」。
            if !yearsToShow.isEmpty {
                thisDayExpandCollapsedTitle = "查看各年"
                thisDayExpandButton.isHidden = false
                thisDayExpandButton.setTitle(thisDayExpanded ? "收起" : thisDayExpandCollapsedTitle, for: .normal)
                thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
                for year in yearsToShow {
                    thisDayExpandStack.addArrangedSubview(thisDayYearRowLabel(year: year, hasEntries: false))
                }
                thisDayExpandStack.isHidden = !thisDayExpanded
            }
            return
        }
        thisDayMainEntry = main
        thisDayMetaLabel.isHidden = false
        thisDayTitleLabel.isHidden = false
        thisDayBodyLabel.isHidden = false
        thisDayBodyLabel.textAlignment = .left
        thisDayBodyLabel.textColor = BearyColors.ink
        // 2026-11-21 日期完全本地化：走共享 helper（中文 M月d日，与卡片同口径）。
        let metaDate = BearyLocalizedDate.dateFromComponents(year: history.year, month: month, day: day, timeZone: BearyLocalizedDate.gmt8) ?? Date()
        var meta = BearyLocalizedDate.yearMonthDayString(from: metaDate, timeZone: BearyLocalizedDate.gmt8)
        if isOwnProfile {
            // 可见性三档实标：仅好友不再误标私密。
            let visValue = BearyVisibility.current(for: main)
            meta += " · \(BearyVisibility.title(for: visValue))"
        }
        thisDayMetaLabel.text = meta
        // 标题行已去掉口径：空标题时整行标题不渲染（不再用 personalTitle 的正文
        // 摘要回退充当标题、与下方正文摘要重复）；有标题的旧日记照常显示。
        // 展开列表行与去年的对话原篇栏仍用 personalTitleAttributed 作行文案（见该函数注释）。
        let thisDayTitle = (main.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        thisDayTitleLabel.attributedText = thisDayTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: thisDayTitle, font: thisDayTitleLabel.font, color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: main.images)
        thisDayTitleLabel.isHidden = thisDayTitle.isEmpty
        if thisDayTitle.isEmpty {
            thisDayTitleGIFOverlay.clear()
        } else {
            thisDayTitleGIFOverlay.attach(to: thisDayTitleLabel, gifKeys: main.images ?? [])
        }
        let body = personalExcerptAttributed(entry: main, limit: 120, font: thisDayBodyLabel.font)
        thisDayBodyLabel.attributedText = body
        thisDayBodyLabel.isHidden = body.length == 0
        thisDayBodyGIFOverlay.attach(to: thisDayBodyLabel, gifKeys: main.images ?? [])
        refreshModuleTagsRow(scrollView: thisDayTagsScrollView, stack: thisDayTagsStack, heightConstraint: thisDayTagsHeightConstraint, tags: main.tags)
        // 展开态按年列出：有记录的年份先标年份、其下再列当年篇；无记录的
        // 年份单行说明——语料到齐标「这一年没有」，未到齐标「尚未检查完」。
        // 单篇单年且无其他往年时不展开（与旧口径同：无可展开内容不露钮）。
        let totalCount = grouped.reduce(0) { $0 + $1.entries.count }
        let hasYearNotes = yearsToShow.contains { groupedByYear[$0] == nil }
        if totalCount > 1 || hasYearNotes {
            thisDayExpandCollapsedTitle = totalCount > 1 ? "展开各年 \(totalCount) 篇" : "查看各年"
            thisDayExpandButton.isHidden = false
            thisDayExpandButton.setTitle(thisDayExpanded ? "收起" : thisDayExpandCollapsedTitle, for: .normal)
            thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
            for year in yearsToShow {
                guard let yearEntries = groupedByYear[year] else {
                    thisDayExpandStack.addArrangedSubview(thisDayYearRowLabel(year: year, hasEntries: false))
                    continue
                }
                thisDayExpandStack.addArrangedSubview(thisDayYearRowLabel(year: year, hasEntries: true))
                for entry in yearEntries {
                    guard let entryId = entry.id else { continue }
                    // Hit44：行高 ≥32、栈间距 8，上下各扩 6 不及间距，不抢邻行热区；视觉不动。
                    let rowButton = BearyHit44Button(type: .system)
                    rowButton.translatesAutoresizingMaskIntoConstraints = false
                    rowButton.setAttributedTitle(personalTitleAttributed(entry: entry, font: UIFont.systemFont(ofSize: 14)), for: .normal)
                    rowButton.setTitleColor(BearyColors.ink, for: .normal)
                    rowButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
                    rowButton.titleLabel?.adjustsFontForContentSizeCategory = true
                    rowButton.titleLabel?.numberOfLines = 1
                    rowButton.contentHorizontalAlignment = .leading
                    rowButton.accessibilityIdentifier = entryId
                    rowButton.addTarget(self, action: #selector(thisDayEntryTapped(_:)), for: .touchUpInside)
                    rowButton.bearyAddPressFeedback()
                    // 内联 GIF 覆盖层：标题里的 [gif:] 只靠它逐帧播，不接
                    // 就只剩首帧静态图；接在 titleLabel 上（不是 button
                    // 本身）。建行时行宽为 0，attach 内部 update 直接短路，
                    // 布局落位后由 refreshThisDayRowGIFs 再刷一次。个人页
                    // 无加表情上下文，长按回调传 nil（空操作）。
                    if let titleLabel = rowButton.titleLabel {
                        let gifOverlay = BearyInlineGIFOverlay()
                        gifOverlay.attach(to: titleLabel, gifKeys: entry.images ?? [])
                        thisDayRowGIFOverlays[entryId] = gifOverlay
                    }
                    thisDayExpandStack.addArrangedSubview(rowButton)
                    NSLayoutConstraint.activate([
                        rowButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                    ])
                }
            }
            thisDayExpandStack.isHidden = !thisDayExpanded
        }
    }

    /// 那年今日展开态的年份行（caption 灰字，与卡片 meta 同款）：
    /// 有记录的年份只标年份（其下再列当年篇）；无记录的年份单行说明——
    /// 语料到齐标「这一年没有」，未到齐标「尚未检查完」。
    private func thisDayYearRowLabel(year: Int, hasEntries: Bool) -> UILabel {
        let label = BearyProfilePersonalModulesCard.metaLabel()
        if hasEntries {
            label.text = "\(year) 年"
        } else {
            label.text = modulesCorpusComplete ? String(format: NSLocalizedString("pastself.year_empty_format", comment: ""), year) : String(format: NSLocalizedString("pastself.year_not_loaded_format", comment: ""), year)
        }
        return label
    }

    // MARK: 批 D —— 与过去的自己对话（不新开页，不走 AI）
    //
    // 两处 UI，同一存储（PastSelfStore，按 viewer 用户 id 隔离）：
    // - 那年今日卡内：入口 / 输入 / 已留话 / 撤回 / 送达提示（仅本人、仅主显篇在时）。
    // - 模块栈顶送达卡：明年同一天并排推送（左原篇、右留话）+ 「再回一句」成年份链。
    // 送达只由留话驱动：无留话不推；送达日未打开不丢（deliverOn <= 今天即送达态，
    // 直到「再回一句」才进入下一年的等待态）。原篇删除 / 私密翻转不删存储行，
    // 可见性每渲染重算（见 PastSelfVisibility），回收站恢复后串自动重现。

    private func pastSelfStore() -> PastSelfStore? {
        guard let userId = viewerUserIdValue ?? SessionManager.shared.currentUser?.id else { return nil }
        return PastSelfStore(userId: userId)
    }

    private func pastSelfToday() -> String {
        // 开发者模式时间旅行（仅内存）：读路径跟假日；写路径 pastSelfNowMs() 保持真实。
        // r25-44：留话送达日按北京时间算，与送达提醒排程（BearyBeijingDay.calendar）
        // 同一口径；设备时区≠北京时，页面送达态与提醒不再各判各的“今天”。
        PastSelfLogic.localDateString(from: BearyDevPreviewState.fakeTodayDate() ?? Date(), calendar: Self.beijingCalendar)
    }

    private func pastSelfNowMs() -> Int {
        Date.nowMs
    }

    /// 2026-11-21 日期完全本地化：中文沿用既有插值，非中文走共享 helper。
    private func pastSelfDisplayDate(_ yyyyMMdd: String) -> String {
        let parts = yyyyMMdd.split(separator: "-")
        guard parts.count == 3,
              let month = Int(parts[1]), let day = Int(parts[2]) else { return yyyyMMdd }
        if !BearyLocalizedDate.isChinese, let year = Int(parts[0]),
           let date = BearyLocalizedDate.dateFromComponents(year: year, month: month, day: day) {
            return BearyLocalizedDate.yearMonthDayString(from: date)
        }
        return "\(parts[0]) 年 \(month) 月 \(day) 日"
    }

    private func pastSelfDisplayMonthDay(_ yyyyMMdd: String) -> String {
        let parts = yyyyMMdd.split(separator: "-")
        guard parts.count == 3,
              let month = Int(parts[1]), let day = Int(parts[2]) else { return yyyyMMdd }
        if !BearyLocalizedDate.isChinese, let year = Int(parts[0]),
           let date = BearyLocalizedDate.dateFromComponents(year: year, month: month, day: day) {
            return BearyLocalizedDate.monthDayString(from: date)
        }
        return "\(month) 月 \(day) 日"
    }

    private func pastSelfYearWord(for yyyyMMdd: String) -> String {
        // 等待态年份口径（第 25 轮 45）：目标年与当年比较，跨年后自动变“今年”。
        guard let year = Int(yyyyMMdd.prefix(4)) else { return "明年" }
        return year <= Calendar.current.component(.year, from: Date()) ? "今年" : "明年"
    }

    private func pastSelfRefreshLayout() {
        if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }
        // 01：留话区 / 那年今日卡住在脚部容器内，只重算表头会让旧脚部
        // 高度钉住（见 2922 行注释）——变化后重算脚部。
        refreshFooterPreservingInputFocus()
    }

    /// 脚部容器内正在输入的文本框（那年今日留话框 / 送达卡回复框）：
    /// 递归找 firstResponder 的 UITextView；没有则返回 nil。
    private func firstResponderTextView(in view: UIView) -> UITextView? {
        if view.isFirstResponder, let textView = view as? UITextView {
            return textView
        }
        for subview in view.subviews {
            if let found = firstResponderTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    /// 脚部重建会把模块容器摘到新容器（短暂离窗），正在输入的框会被迫
    /// resign：先记下焦点与选区，重建后恢复，键盘不断。
    private func refreshFooterPreservingInputFocus() {
        let editingTextView = firstResponderTextView(in: modulesContainer)
        let editingSelection = editingTextView?.selectedRange
        refreshFooter()
        if let editingTextView = editingTextView,
           let selection = editingSelection,
           editingTextView.window != nil {
            editingTextView.becomeFirstResponder()
            // r25-47：NSRange 按 UTF-16 计，须用 utf16.count 截断；用 Swift 字符数
            // .count 时，含组合字符/表情的文本会把光标截到错误位置。
            let length = (editingTextView.text ?? "").utf16.count
            let location = min(selection.location, length)
            editingTextView.selectedRange = NSRange(location: location, length: min(selection.length, max(length - location, 0)))
        }
    }

    private func pastSelfDenyShake(_ view: UIView) {
        BearyIconMotion.denyShake(on: view, key: "pastSelfDenyShake")
    }

    private func pastSelfVisibleEntries() -> [Entry] {
        BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
    }

    private func renderPastSelf(visible: [Entry]) {
        guard modulesCorpusComplete, isOwnProfile, pastSelfStore() != nil else {
            pastSelfDeliveryCard.isHidden = true
            pastSelfThisDaySection.isHidden = true
            return
        }
        renderPastSelfThisDay(visible: visible)
        renderPastSelfDelivery(visible: visible)
    }

    private func renderPastSelfThisDay(visible: [Entry]) {
        pastSelfEntryRow.isHidden = true
        pastSelfComposeSection.isHidden = true
        pastSelfWaitingSection.isHidden = true
        pastSelfSyncPendingLabel.isHidden = true
        pastSelfSyncRetryButton.isHidden = true
        pastSelfDueNoteLabel.isHidden = true
        // 无主显篇 = 往年今天没写：不留入口、不硬推（一年没写不推的客户端一侧）。
        // 开发者模式假篇（dev- 前缀）同样不留入口：留话会写真实存储，不能挂假篇上。
        guard let main = thisDayMainEntry, let mainId = main.id, !mainId.isEmpty,
              !mainId.hasPrefix("dev-"), let store = pastSelfStore() else {
            pastSelfThisDaySection.isHidden = true
            return
        }
        pastSelfThisDaySection.isHidden = false
        let all = store.loadAll()
        let today = pastSelfToday()
        switch PastSelfLogic.threadState(all, chainId: mainId, today: today) {
        case .none:
            if pastSelfComposingThisDay {
                pastSelfComposeSection.isHidden = false
                // 09：只在草稿真变了时重设 text——打字中触发渲染时重设会扰动光标。
                if pastSelfComposeView.text != pastSelfThisDayDraft {
                    pastSelfComposeView.text = pastSelfThisDayDraft
                }
                pastSelfComposeHintLabel.text = "明年同一天（\(pastSelfDisplayDate(pastSelfThisDayDeliverOn))，北京时间）会和这篇日记一起送达。在此之前仅你可见。"
            } else {
                pastSelfEntryRow.isHidden = false
            }
        case .waiting(let message):
            pastSelfWaitingSection.isHidden = false
            // r25-48：未同步（localOnly）时标明仅保存在本机；服务端创建回包一到
            // 即去 localOnly 化，重渲染后该后缀自动消失。提交 toast 文案不动。
            // 年份词走 main 的 pastSelfYearWord（#1648 动态今年/明年），不写死“明年”。
            pastSelfWaitingStatusLabel.text = "已留话 · \(pastSelfYearWord(for: message.deliverOn)) \(pastSelfDisplayMonthDay(message.deliverOn))见" + (message.localOnly ? " · 仅保存在本机，等待同步" : "")
            pastSelfWaitingBodyLabel.text = message.body
            // 等待态按 localOnly 区分：仅本设备行显「仅保存在本设备，等待同步」，
            // 已同步行只留原句（原句即已同步态，不另加字样）；网络/5xx 创建
            // 失败过的行改显「同步失败，点按重试」，点按重发创建（见
            // pastSelfSyncRetryTapped）。业务码拒绝不给重试，只显等待同步。
            if message.localOnly {
                pastSelfSyncPendingLabel.text = NSLocalizedString("profile.local_only_pending_sync", comment: "")
                let failed = pastSelfCreateFailedLocalIds.contains(message.id)
                pastSelfSyncPendingLabel.isHidden = failed
                pastSelfSyncRetryButton.isHidden = !failed
            } else {
                pastSelfSyncPendingLabel.isHidden = true
                pastSelfSyncRetryButton.isHidden = true
            }
        case .due:
            pastSelfDueNoteLabel.isHidden = false
            pastSelfDueNoteLabel.text = NSLocalizedString("pastself.due.note", comment: "")
        case .answered(let waiting, _):
            pastSelfDueNoteLabel.isHidden = false
            // r25-48：同上，未同步时标明仅保存在本机；年份词走 main 的 pastSelfYearWord。
            pastSelfDueNoteLabel.text = String(format: NSLocalizedString("pastself.answered.note_format", comment: ""), pastSelfYearWord(for: waiting.deliverOn), pastSelfDisplayMonthDay(waiting.deliverOn)) + (waiting.localOnly ? NSLocalizedString("pastself.answered.local_only", comment: "") : "")
        }
        pastSelfRefreshLayout()
    }

    @objc private func pastSelfEntryTapped() {
        guard thisDayMainEntry?.id != nil, pastSelfStore() != nil else { return }
        guard let deliverOn = PastSelfLogic.nextYearDateString(fromMs: pastSelfNowMs(), calendar: Self.beijingCalendar) else {
            BearyToast.show(in: view, message: NSLocalizedString("pastself.date_failed_try_another_day", comment: ""))
            return
        }
        pastSelfThisDayDeliverOn = deliverOn
        pastSelfThisDayDraft = ""
        pastSelfComposingThisDay = true
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    @objc private func pastSelfComposeCancelTapped() {
        // r25-46：无内容直接收起；有内容先确认，防误触丢字（叉叉/下滑关 sheet
        // 不跑回调，草稿原样保留，下次打开还在）。
        let hasContent = !pastSelfThisDayDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(pastSelfComposeView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasContent else {
            pastSelfComposingThisDay = false
            pastSelfThisDayDraft = ""
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        BearyConfirmSheet.show(from: self, title: "放弃这句话？", message: "已写的内容会清空。", actions: [
            BearyConfirmSheet.Action(title: "放弃", style: .destructive) { [weak self] in
                guard let strongSelf = self else { return }
                strongSelf.pastSelfComposingThisDay = false
                strongSelf.pastSelfThisDayDraft = ""
                strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
            },
            BearyConfirmSheet.Action(title: "继续写", style: .cancel),
        ])
    }

    @objc private func pastSelfComposeSubmitTapped() {
        guard let main = thisDayMainEntry, let mainId = main.id, let store = pastSelfStore() else { return }
        // 开发者模式假篇（dev- 前缀）：纵深防御，留话不写真实存储。
        guard !mainId.hasPrefix("dev-") else {
            BearyToast.show(in: view, message: "预览数据，不能留话")
            return
        }
        let text = pastSelfComposeView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(pastSelfComposeSubmitButton)
            BearyToast.show(in: view, message: "先写一句话")
            return
        }
        guard text.count <= PastSelfLogic.maxBodyLength else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(pastSelfComposeSubmitButton)
            BearyToast.show(in: view, message: "一句话最多 \(PastSelfLogic.maxBodyLength) 字")
            return
        }
        guard let message = store.add(originEntryId: mainId, body: text, createdAtMs: pastSelfNowMs(), calendar: Self.beijingCalendar) else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(pastSelfComposeSubmitButton)
            // 审计登录杂项：等待中超限时拒绝新留话并行内提示（不关编辑器、不清草稿，
            // 用户撤回一句或等送达后可再写）；其余拒绝（该链已有等待中）沿用旧文案。
            if store.lastRejection == .waitingCapped {
                BearyToast.show(in: view, message: "留话已满 200 条，等待中的留话不能丢，撤回一句或等送达后再写")
                return
            }
            // 审计新一轮 05：本地存储读不出来，旧留话还保留着，先别写新的。
            if store.lastRejection == .storeCorrupt {
                BearyToast.show(in: view, message: "留话暂时读不出来，旧的还留着，等恢复后再写")
                return
            }
            pastSelfComposingThisDay = false
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        pastSelfComposingThisDay = false
        pastSelfThisDayDraft = ""
        // 裁剪发生时给一次提示（不是只说“满了”）：旧留话仍在服务端，
        // 换设备登录可恢复。未裁剪时沿用旧的成功提示；新 toast 会清掉
        // 旧 toast，两者只取其一。计数在 add 刚返回时立刻读走——后续
        // 的创建回包还会走 save，读晚了计数会被清零。
        let trimmed = store.takeTrimmedCount()
        pastSelfPushCreate(message)
        BearyHaptics.publishSuccess()
        if trimmed > 0 {
            BearyToast.show(in: view, message: "已保留最近 200 条，旧留话仍在服务端，换设备登录可恢复")
        } else {
        }
        // 本地通知：新留话排一条送达日早上 9:00 的提醒。
        BearyLocalNotifications.shared.refreshAll(force: true)
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    @objc private func pastSelfRevokeTapped() {
        guard let main = thisDayMainEntry, let mainId = main.id, let store = pastSelfStore() else { return }
        let today = pastSelfToday()
        guard let waiting = PastSelfLogic.waitingMessage(store.loadAll(), chainId: mainId, today: today) else {
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        if store.revoke(messageId: waiting.id, nowMs: pastSelfNowMs(), today: today) {
            if waiting.localOnly {
                // 服务端从未签发该 id：不拿本地 ps_… id 发撤回（无行可撤），
                // 先记待撤回；创建回包一到即按服务端 id 补发（见 pastSelfPushCreate）。
                // 界面先收起留话（见下 render），只提示正在同步，不谎称已撤回。
                pastSelfPendingRevokeLocalIds.insert(waiting.id)
                BearyToast.show(in: view, message: "正在同步撤回")
            } else {
                // 服务端已知行：先记待确认，撤回确认回包到了才提示「已撤回」，
                // 不在发请求前谎称已撤回；失败在 pastSelfPushRevoke 里明示。
                // r25-49 点按处语义已由 main 的待确认集实现，PR 的回调版不再另加
                // （与待确认集机制重复弹「已撤回」）；直接点按仍报“正在同步撤回”。
                pastSelfPendingRevokeLocalIds.insert(waiting.id)
                pastSelfPushRevoke(waiting.id)
                BearyToast.show(in: view, message: "正在同步撤回")
            }
            // 本地通知：撤回即取消该留话的送达提醒。
            BearyLocalNotifications.shared.refreshAll(force: true)
        } else {
            BearyToast.show(in: view, message: "这句话已送达，撤回不了了")
        }
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    /// 等待态同步失败重试：只重发当前这条等待中的留话创建（走留话自己的
    /// pastSelfPushCreate，不复用日记/回收站的 kickForCurrentUser）。
    /// 点按即把行切回「仅保存在本设备，等待同步」（在途守卫防重复提交；
    /// 再失败时回包会把重试钮带回来，成功则行变已同步态）。
    @objc private func pastSelfSyncRetryTapped() {
        guard let main = thisDayMainEntry, let mainId = main.id, let store = pastSelfStore() else { return }
        let today = pastSelfToday()
        guard let waiting = PastSelfLogic.waitingMessage(store.loadAll(), chainId: mainId, today: today),
              waiting.localOnly else { return }
        pastSelfCreateFailedLocalIds.remove(waiting.id)
        pastSelfPushCreate(waiting)
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    /// 单链的送达节数据：有已送达行才返回；纯等待串返回 nil（只在那年今日卡内出现）。
    /// 全量渲染与回前台定点插入共用同一份算口，不各写一套状态机。
    private func pastSelfDeliveredSectionData(chainId: String, all: [PastSelfMessage], today: String, visible: [Entry]) -> (messages: [PastSelfMessage], latestDelivered: PastSelfMessage, origin: Entry?, visibility: PastSelfContentVisibility, isAnswered: Bool, waiting: PastSelfMessage?)? {
        let state = PastSelfLogic.threadState(all, chainId: chainId, today: today)
        let messages: [PastSelfMessage]
        let isAnswered: Bool
        let waiting: PastSelfMessage?
        switch state {
        case .due(let chainMessages, _):
            messages = chainMessages
            isAnswered = false
            waiting = nil
        case .answered(let waitingMessage, let chainMessages):
            messages = chainMessages
            isAnswered = true
            waiting = waitingMessage
        case .none, .waiting:
            return nil
        }
        // 送达卡只放已送达过的串；纯等待串只在那年今日卡内出现。
        let delivered = messages.filter { PastSelfLogic.isDue(deliverOn: $0.deliverOn, today: today) }
        guard let latestDelivered = delivered.last else { return nil }
        // 原篇在到齐语料里找不到 = 已删（占位态，不渲染任何正文与留话）。
        let origin = visible.first { $0.id == chainId }
        let visibility = PastSelfVisibility.viewerVisibility(origin: origin, viewerIsAuthor: true, corpusComplete: true) ?? .deleted
        return (messages, latestDelivered, origin, visibility, isAnswered, waiting)
    }

    private func renderPastSelfDelivery(visible: [Entry]) {
        // 09：重建前记下正在输入的串与选区——各节重建会把输入框摘出
        // 窗口（丢焦点），重建后凭缓存的同一个框恢复。
        let editingChainId = pastSelfReplyingChainId
        var editingSelection: NSRange?
        if let editingChainId = editingChainId,
           let editingCompose = pastSelfReplyComposeViews[editingChainId],
           editingCompose.textView.isFirstResponder {
            editingSelection = editingCompose.textView.selectedRange
        }
        for arrangedView in pastSelfDeliveryStack.arrangedSubviews {
            pastSelfDeliveryStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }
        // 送达卡全量重建：旧节连同旧 bodyLabel 一起丢弃，先清掉各链的
        // 原篇 GIF 覆盖视图，防旧覆盖视图泄漏；重建后只留仍有节的链。
        for overlay in pastSelfOriginGIFOverlays.values { overlay.clear() }
        guard let store = pastSelfStore() else {
            pastSelfDeliveryCard.isHidden = true
            pastSelfDeliveredChainIds = []
            pastSelfOriginGIFOverlays = [:]
            return
        }
        var all = store.loadAll()
        let today = pastSelfToday()
        // 开发者模式模拟送达卡（仅内存）：在栈顶插一句今天送达的假留话；
        // chainId 取首篇可见原篇 id，回复提交时凭它拦截写操作。
        if BearyDevPreviewState.pastSelfDeliveryPreview,
           let originId = visible.first?.id, !originId.isEmpty {
            all.append(BearyDeveloperMode.shared.makeFakePastSelfMessage(chainId: originId, today: today))
            BearyDevPreviewState.fakePastSelfChainId = originId
        } else {
            BearyDevPreviewState.fakePastSelfChainId = nil
        }
        var chainIds: [String] = []
        for message in all where !chainIds.contains(message.chainId) {
            chainIds.append(message.chainId)
        }
        var sections: [UIView] = []
        var sectionChainIds: [String] = []
        for chainId in chainIds {
            guard let data = pastSelfDeliveredSectionData(chainId: chainId, all: all, today: today, visible: visible) else { continue }
            sections.append(pastSelfDeliverySection(
                chainId: chainId, messages: data.messages, latestDelivered: data.latestDelivered,
                origin: data.origin, visibility: data.visibility, isAnswered: data.isAnswered, waiting: data.waiting))
            sectionChainIds.append(chainId)
            // 已送达基线：全量重建时见过的到期行都记下，回前台复核时只有
            // 新到期的行才滑入，旧行不再重复动画。
            for message in data.messages where PastSelfLogic.isDue(deliverOn: message.deliverOn, today: today) {
                pastSelfKnownDeliveredIds.insert(message.id)
            }
        }
        for section in sections {
            pastSelfDeliveryStack.addArrangedSubview(section)
        }
        pastSelfDeliveredChainIds = sectionChainIds
        pastSelfOriginGIFOverlays = pastSelfOriginGIFOverlays.filter { sectionChainIds.contains($0.key) }
        pastSelfDeliveryCard.isHidden = sections.isEmpty
        pastSelfRefreshLayout()
        // 09：输入框已随新节回到窗口（同一对象），焦点与选区恢复；
        // 串已不在（删串 / 已回过）时不恢复。缓存只留仍有节的串。
        if let editingChainId = editingChainId,
           let selection = editingSelection,
           let compose = pastSelfReplyComposeViews[editingChainId],
           compose.window != nil {
            compose.textView.becomeFirstResponder()
            // r25-47：同上，NSRange 按 UTF-16 计。
            let length = (compose.textView.text ?? "").utf16.count
            let location = min(selection.location, length)
            compose.textView.selectedRange = NSRange(location: location, length: min(selection.length, max(length - location, 0)))
        }
        pastSelfReplyComposeViews = pastSelfReplyComposeViews.filter { sectionChainIds.contains($0.key) }
    }

    /// 送达卡原篇栏 GIF 覆盖层跟帧刷新：建节时 bodyLabel 尚未落位（宽为
    /// 0，attach 内部直接短路），布局落位后按当前文本 / 宽度重算矩形；
    /// 签名未变时内部短路，不重载。只刷原篇栏，右栏留话不配覆盖层。
    private func refreshPastSelfOriginGIFs() {
        for overlay in pastSelfOriginGIFOverlays.values { overlay.update() }
    }

    // MARK: 过去的自己对话 —— 回前台 / 时间显著变化时复核送达日
    //
    // 此前 renderPastSelfDelivery 是全量销毁重建（每次渲染重读日期、重建已送达
    // 列表），回前台或系统时间显著变化时从不复核日期（viewWillAppear /
    // pageDidReturn 均不调 renderModules / renderPastSelf），跨过送达日回来
    // 也不会出现那句话。此处只复核日期：按留话 id 找出刚到期的那条，定点插入
    // 它的节并 0.25 秒短距滑入；其余节不动，正在「再回一句」的串留在原位。

    @objc private func pastSelfRecheckDue(_ notification: Notification) {
        guard modulesCorpusComplete, isOwnProfile, let store = pastSelfStore() else { return }
        let all = store.loadAll()
        let today = pastSelfToday()
        // 刚到期：今天已送达、且此前从未在送达卡里出现过的留话 id。
        let newlyDue = all.filter { PastSelfLogic.isDue(deliverOn: $0.deliverOn, today: today) && !pastSelfKnownDeliveredIds.contains($0.id) }
        guard !newlyDue.isEmpty else { return }
        for message in newlyDue { pastSelfKnownDeliveredIds.insert(message.id) }
        // 那年今日卡的状态也可能翻了（等待中 → 已送达提示），一并重算；
        // 送达卡本身只定点插新节 / 原位换旧节，不整栈重建。
        renderPastSelfThisDay(visible: pastSelfVisibleEntries())
        let visible = pastSelfVisibleEntries()
        var chainIds: [String] = []
        for message in all where !chainIds.contains(message.chainId) {
            chainIds.append(message.chainId)
        }
        // 已送达链的顺序与全量渲染一致（首次出现序）；新节按此顺序插到栈内对应位置。
        var deliveredChainIds: [String] = []
        for chainId in chainIds {
            guard pastSelfDeliveredSectionData(chainId: chainId, all: all, today: today, visible: visible) != nil else { continue }
            deliveredChainIds.append(chainId)
        }
        var newlyDueChainIds: [String] = []
        for message in newlyDue where !newlyDueChainIds.contains(message.chainId) {
            newlyDueChainIds.append(message.chainId)
        }
        for chainId in newlyDueChainIds {
            guard let data = pastSelfDeliveredSectionData(chainId: chainId, all: all, today: today, visible: visible) else { continue }
            let section = pastSelfDeliverySection(
                chainId: chainId, messages: data.messages, latestDelivered: data.latestDelivered,
                origin: data.origin, visibility: data.visibility, isAnswered: data.isAnswered, waiting: data.waiting)
            if let existingIndex = pastSelfDeliveredChainIds.firstIndex(of: chainId) {
                // 该串已在卡内（再回一句的跟进到期）：只换本节，旧节原位替换，
                // 其余串不动；草稿仍在 pastSelfReplyDrafts 里，重建时恢复。
                let old = pastSelfDeliveryStack.arrangedSubviews[existingIndex]
                pastSelfDeliveryStack.removeArrangedSubview(old)
                old.removeFromSuperview()
                pastSelfDeliveryStack.insertArrangedSubview(section, at: existingIndex)
            } else {
                let index = deliveredChainIds.firstIndex(of: chainId) ?? pastSelfDeliveryStack.arrangedSubviews.count
                let clamped = min(index, pastSelfDeliveryStack.arrangedSubviews.count)
                pastSelfDeliveryStack.insertArrangedSubview(section, at: clamped)
                pastSelfDeliveredChainIds.insert(chainId, at: clamped)
            }
            // 刚到期那条单节滑入：0.25 秒短距（只走 transform / opacity 合成层，
            // 不触发布局）；减动效开启时直接出现，不做位移动画。
            if UIAccessibility.isReduceMotionEnabled {
                section.alpha = 1
            } else {
                section.alpha = 0
                section.transform = CGAffineTransform(translationX: 0, y: 8)
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
                    section.alpha = 1
                    section.transform = .identity
                })
            }
        }
        pastSelfDeliveryCard.isHidden = pastSelfDeliveryStack.arrangedSubviews.isEmpty
        // 送达卡从空变有、且模块容器此前因各卡全空而塌掉时，把容器一并恢复，
        // 否则新节插进了隐藏的容器里、用户仍看不见（与 renderModules 的显隐口径一致）。
        if !pastSelfDeliveryCard.isHidden, modulesContainer.isHidden {
            modulesContainer.isHidden = false
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }
        }
        pastSelfRefreshLayout()
    }

    private func pastSelfSideColumn(title: String, body: NSAttributedString, barColor: UIColor) -> UIView {
        pastSelfSideColumnWithBodyLabel(title: title, body: body, barColor: barColor).view
    }

    private func pastSelfSideColumnWithBodyLabel(title: String, body: NSAttributedString, barColor: UIColor) -> (view: UIView, bodyLabel: UILabel) {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = BearyColors.surface2
        container.layer.cornerRadius = 12
        container.clipsToBounds = true
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = barColor
        container.addSubview(bar)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 6
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.captionFont()
        titleLabel.textColor = BearyColors.gray
        titleLabel.text = title
        let bodyLabel = UILabel()
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.font = UIFont.systemFont(ofSize: 13)
        bodyLabel.textColor = BearyColors.ink
        bodyLabel.numberOfLines = 0
        bodyLabel.attributedText = body
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(bodyLabel)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bar.widthAnchor.constraint(equalToConstant: 3),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        return (container, bodyLabel)
    }

    private func pastSelfMetaLabel() -> UILabel {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        return labelValue
    }

    private func pastSelfDeliverySection(chainId: String, messages: [PastSelfMessage], latestDelivered: PastSelfMessage, origin: Entry?, visibility: PastSelfContentVisibility, isAnswered: Bool, waiting: PastSelfMessage?) -> UIView {
        let section = UIStackView()
        section.translatesAutoresizingMaskIntoConstraints = false
        section.axis = .vertical
        section.spacing = 10
        // 推送头：compare 图标（待注册时为占位标注）+ 送达日期。
        let headerRow = UIStackView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.axis = .horizontal
        headerRow.spacing = 8
        headerRow.alignment = .center
        headerRow.addArrangedSubview(PastSelfIconView(imagesetName: "icon_compare", pointSize: 20))
        let headerLabel = pastSelfMetaLabel()
        headerLabel.text = "\(pastSelfDisplayDate(latestDelivered.deliverOn)) · 一年前的对话回来了"
        headerRow.addArrangedSubview(headerLabel)
        section.addArrangedSubview(headerRow)
        // 原篇已删：整节只留占位，不渲染原篇正文与留话内容（存储行保留，
        // 回收站恢复后原篇重回语料，串自动重现）。
        if visibility == .deleted {
            let deletedRow = UIStackView()
            deletedRow.translatesAutoresizingMaskIntoConstraints = false
            deletedRow.axis = .horizontal
            deletedRow.spacing = 8
            deletedRow.alignment = .center
            let trashView = UIImageView(image: BearyIconImages.image(named: "icon_trash", pointSize: 20))
            trashView.translatesAutoresizingMaskIntoConstraints = false
            trashView.tintColor = BearyColors.gray
            deletedRow.addArrangedSubview(trashView)
            let deletedLabel = UILabel()
            deletedLabel.translatesAutoresizingMaskIntoConstraints = false
            deletedLabel.font = BearyDynamicType.sectionTitleFont()
            deletedLabel.adjustsFontForContentSizeCategory = true
            deletedLabel.textColor = BearyColors.ink
            deletedLabel.text = "原篇已删除"
            deletedRow.addArrangedSubview(deletedLabel)
            section.addArrangedSubview(deletedRow)
            let deletedNote = pastSelfMetaLabel()
            deletedNote.text = "对话已隐藏，隐藏期间不展示正文。恢复日记后，对话会再次出现。"
            section.addArrangedSubview(deletedNote)
            return section
        }
        // 原篇翻回私密：作者仍看全文，但带「仅你可见」提示（他人永远看不到本卡）。
        if visibility == .privateNote {
            let privateRow = UIStackView()
            privateRow.translatesAutoresizingMaskIntoConstraints = false
            privateRow.axis = .horizontal
            privateRow.spacing = 8
            privateRow.alignment = .center
            let eyeView = UIImageView(image: BearyIconImages.image(named: "icon_eye_off", pointSize: 16))
            eyeView.translatesAutoresizingMaskIntoConstraints = false
            eyeView.tintColor = BearyColors.gray
            privateRow.addArrangedSubview(eyeView)
            let privateLabel = pastSelfMetaLabel()
            privateLabel.text = "原篇已设为私密，仅你可见"
            privateRow.addArrangedSubview(privateLabel)
            section.addArrangedSubview(privateRow)
        }
        // 并排对照：左边去年原篇、右边今年留话。
        let sideRow = UIStackView()
        sideRow.translatesAutoresizingMaskIntoConstraints = false
        sideRow.axis = .horizontal
        sideRow.spacing = 10
        sideRow.distribution = .fillEqually
        sideRow.alignment = .top
        let originDate = origin.map { personalDateString(timestampMs: $0.createdAt) }
        let originBody = origin.map { personalExcerptAttributed(entry: $0, limit: 200, font: UIFont.systemFont(ofSize: 13)) } ?? NSAttributedString(string: "")
        let originText = originBody.length == 0 ? (origin.map { personalTitleAttributed(entry: $0, font: UIFont.systemFont(ofSize: 13)) } ?? NSAttributedString(string: "")) : originBody
        // 外层括号只为让标题行与原行逐字节一致：存量文案不动，
        // i18n-guard 只扫新增行，右栏「今年留话」行同款未动。
        let originColumn = (pastSelfSideColumnWithBodyLabel(
            title: "去年原篇 · \(originDate ?? "")", body: originText, barColor: BearyColors.gray))
        sideRow.addArrangedSubview(originColumn.view)
        // 去年原篇栏的 [gif:] 动图：UILabel 附件只剩首帧，覆盖层逐帧播；
        // 右栏今年留话没有图片 key，不配。单节重建（回前台复核原位换节）
        // 时先清掉旧覆盖视图再绑新 label，防旧视图串位到新节。
        let originGIFOverlay = pastSelfOriginGIFOverlays[chainId] ?? BearyInlineGIFOverlay()
        pastSelfOriginGIFOverlays[chainId] = originGIFOverlay
        originGIFOverlay.clear()
        originGIFOverlay.attach(to: originColumn.bodyLabel, gifKeys: origin?.images ?? [], onLongPressGIF: nil)
        let writtenDate = pastSelfDisplayDate(PastSelfLogic.localDateString(fromMs: latestDelivered.createdAtMs, calendar: Self.beijingCalendar))
        sideRow.addArrangedSubview(pastSelfSideColumn(
            title: "今年留话 · 写于 \(writtenDate)", body: BearyText.inlineAttributedText(from: latestDelivered.body, font: UIFont.systemFont(ofSize: 13), color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark), barColor: BearyColors.gray))
        section.addArrangedSubview(sideRow)
        // 年份链：原篇年 + 每条留话的送达年（已撤回行已在 liveChainMessages 里排除）。
        var chainParts: [String] = []
        if let createdAt = origin?.createdAt {
            let year = Self.beijingCalendar.component(.year, from: Date(millisecondsSince1970: createdAt))
            chainParts.append("\(year) 原篇")
        }
        for message in messages {
            chainParts.append("\(message.deliverOn.prefix(4)) 留话")
        }
        if !chainParts.isEmpty {
            let chainLabel = pastSelfMetaLabel()
            chainLabel.text = chainParts.joined(separator: " → ")
            section.addArrangedSubview(chainLabel)
        }
        // 下方动作：未回过 → 「再回一句」；已回过 → 明年见提示，不再出按钮。
        if isAnswered, let waiting = waiting {
            let answeredNote = pastSelfMetaLabel()
            // r25-48：同上，未同步时标明仅保存在本机；年份词走 main 的 pastSelfYearWord。
            answeredNote.text = String(format: NSLocalizedString("pastself.answered.note_format", comment: ""), pastSelfYearWord(for: waiting.deliverOn), pastSelfDisplayMonthDay(waiting.deliverOn)) + (waiting.localOnly ? NSLocalizedString("pastself.answered.local_only", comment: "") : "")
            section.addArrangedSubview(answeredNote)
        } else if pastSelfReplyingChainId == chainId {
            // 09：按 chainId 复用输入框——服务端回包重建各节时不再新建
            // （新建会丢焦点与选区）；复用时只在草稿真变了时重设 text，
            // 避免重设扰动光标。焦点与选区由 renderPastSelfDelivery 在
            // 重建前后恢复。
            let compose: PastSelfComposeView
            if let cached = pastSelfReplyComposeViews[chainId] {
                compose = cached
            } else {
                compose = PastSelfComposeView(placeholder: "再回一句，给明年的自己…")
                pastSelfReplyComposeViews[chainId] = compose
            }
            compose.accessibilityIdentifier = chainId
            let draft = pastSelfReplyDrafts[chainId] ?? ""
            if compose.text != draft {
                compose.text = draft
            }
            compose.onTextChange = { [weak self] text in
                self?.pastSelfReplyDrafts[chainId] = text
            }
            section.addArrangedSubview(compose)
            let buttonsRow = UIStackView()
            buttonsRow.translatesAutoresizingMaskIntoConstraints = false
            buttonsRow.axis = .horizontal
            buttonsRow.spacing = 10
            let submitButton = BearyButton.make(style: .primaryPill(.ink), title: "再回一句")
            submitButton.translatesAutoresizingMaskIntoConstraints = false
            submitButton.accessibilityIdentifier = chainId
            submitButton.addTarget(self, action: #selector(pastSelfReplySubmitTapped(_:)), for: .touchUpInside)
            submitButton.bearyAddPressFeedback()
            let cancelButton = BearyButton.make(style: .secondaryOutline(.regular), title: "取消")
            cancelButton.translatesAutoresizingMaskIntoConstraints = false
            cancelButton.accessibilityIdentifier = chainId
            cancelButton.addTarget(self, action: #selector(pastSelfReplyCancelTapped(_:)), for: .touchUpInside)
            cancelButton.bearyAddPressFeedback()
            buttonsRow.addArrangedSubview(submitButton)
            buttonsRow.addArrangedSubview(cancelButton)
            NSLayoutConstraint.activate([
                submitButton.heightAnchor.constraint(equalToConstant: 44),
                cancelButton.heightAnchor.constraint(equalToConstant: 44),
            ])
            section.addArrangedSubview(buttonsRow)
        } else {
            let replyButton = BearyButton.make(style: .primaryPill(.ink), title: "再回一句")
            replyButton.translatesAutoresizingMaskIntoConstraints = false
            replyButton.accessibilityIdentifier = chainId
            replyButton.addTarget(self, action: #selector(pastSelfReplyTapped(_:)), for: .touchUpInside)
            replyButton.bearyAddPressFeedback()
            section.addArrangedSubview(replyButton)
            NSLayoutConstraint.activate([
                replyButton.heightAnchor.constraint(equalToConstant: 44),
            ])
        }
        return section
    }

    @objc private func pastSelfReplyTapped(_ sender: UIButton) {
        guard let chainId = sender.accessibilityIdentifier, !chainId.isEmpty else { return }
        pastSelfReplyingChainId = chainId
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    @objc private func pastSelfReplyCancelTapped(_ sender: UIButton) {
        // r25-46：同留话输入取消——无内容直接收起，有内容先确认再清草稿。
        guard let chainId = sender.accessibilityIdentifier, !chainId.isEmpty else {
            pastSelfReplyingChainId = nil
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        let draft = pastSelfReplyDrafts[chainId] ?? ""
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            pastSelfReplyDrafts[chainId] = nil
            pastSelfReplyingChainId = nil
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        BearyConfirmSheet.show(from: self, title: "放弃这句话？", message: "已写的内容会清空。", actions: [
            BearyConfirmSheet.Action(title: "放弃", style: .destructive) { [weak self] in
                guard let strongSelf = self else { return }
                strongSelf.pastSelfReplyDrafts[chainId] = nil
                strongSelf.pastSelfReplyingChainId = nil
                strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
            },
            BearyConfirmSheet.Action(title: "继续写", style: .cancel),
        ])
    }

    @objc private func pastSelfReplySubmitTapped(_ sender: UIButton) {
        guard let chainId = sender.accessibilityIdentifier, !chainId.isEmpty,
              let store = pastSelfStore() else { return }
        // 开发者模式模拟送达卡：假串的回复不写库（假留话只在内存里）。
        if BearyDevPreviewState.pastSelfDeliveryPreview,
           let fakeChainId = BearyDevPreviewState.fakePastSelfChainId,
           chainId == fakeChainId {
            BearyToast.show(in: view, message: "预览数据，不能回复")
            return
        }
        let text = (pastSelfReplyDrafts[chainId] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(sender)
            BearyToast.show(in: view, message: "先写一句话")
            return
        }
        guard text.count <= PastSelfLogic.maxBodyLength else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(sender)
            BearyToast.show(in: view, message: "一句话最多 \(PastSelfLogic.maxBodyLength) 字")
            return
        }
        guard let message = store.add(originEntryId: chainId, body: text, createdAtMs: pastSelfNowMs(), calendar: Self.beijingCalendar) else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(sender)
            // 审计登录杂项：同上，等待中超限时只提示、不清回复态与草稿。
            if store.lastRejection == .waitingCapped {
                BearyToast.show(in: view, message: "留话已满 200 条，等待中的留话不能丢，撤回一句或等送达后再写")
                return
            }
            // 审计新一轮 05：本地存储读不出来，旧留话还保留着，先别写新的。
            if store.lastRejection == .storeCorrupt {
                BearyToast.show(in: view, message: "留话暂时读不出来，旧的还留着，等恢复后再写")
                return
            }
            pastSelfReplyingChainId = nil
            pastSelfReplyDrafts[chainId] = nil
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        pastSelfReplyingChainId = nil
        pastSelfReplyDrafts[chainId] = nil
        // 同上：裁剪发生时给一次提示，旧留话仍在服务端；计数在 add 刚返回时
        // 立刻读走，后续的创建回包还会走 save，读晚了计数会被清零。
        let trimmed = store.takeTrimmedCount()
        pastSelfPushCreate(message)
        BearyHaptics.publishSuccess()
        if trimmed > 0 {
            BearyToast.show(in: view, message: "已保留最近 200 条，旧留话仍在服务端，换设备登录可恢复")
        } else {
        }
        // 本地通知：续一年留话排一条新送达日早上 9:00 的提醒。
        BearyLocalNotifications.shared.refreshAll(force: true)
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    // MARK: 过去的自己对话 —— 服务端同步（最佳努力；后端未上线时静默走本地）

    private func pastSelfSyncFromServer(generation: Int) {
        guard isOwnProfile, pastSelfStore() != nil else { return }
        BearyAPI.shared.fetchPastSelfMessages { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      strongSelf.isOwnProfile,
                      let store = strongSelf.pastSelfStore() else { return }
                switch result {
                case .success(let response):
                    store.mergeServerRows(response.messages ?? [])
                    // 补推：未同步行创建、已撤回行撤回；失败静默，本地仍是事实来源。
                    // 已撤回的本地未同步行也创建——创建回包一到即按服务端 id
                    // 补发撤回（见 pastSelfPushCreate），不复活、不丢撤回；
                    // 在途守卫保证手动创建在途时同步不对同一行再发一次创建。
                    let all = store.loadAll()
                    for row in all where row.localOnly {
                        strongSelf.pastSelfPushCreate(row)
                    }
                    for row in all where row.revokedAtMs != nil && !row.localOnly && !row.revokeSynced {
                        strongSelf.pastSelfPushRevoke(row.id)
                    }
                    strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                    strongSelf.pastSelfRefreshLayout()
                case .failure:
                    // 后端未上线（404）或断网：本地存储即事实来源，不弹 toast。
                    // r25-48：未同步态由等待区状态行标明（localOnly 后缀），此处不补 toast。
                    break
                }
            }
        }
    }

    /// 留话创建失败是否可重试：只认网络失败与 5xx。业务码拒绝（4xx 带码，
    /// 如重复提交）不重试——重发无用（见 createPastSelfMessage 契约）。
    /// 注意 5xx 也可能带 error 体（mapStatus 会升成 .server(码, 500)），
    /// 故按第二值的 HTTP 状态判，不按有无业务码判。
    private func pastSelfCreateErrorIsRetryable(_ error: APIError) -> Bool {
        switch error {
        case .network: return true
        case .http(let status, _): return status >= 500
        case .server(_, let status): return (status ?? 0) >= 500
        default: return false
        }
    }

    private func pastSelfPushCreate(_ message: PastSelfMessage) {
        let localId = message.id
        // 在途守卫：同一本地行只发一次创建（同步扫描与手动提交共用一条任务）。
        guard !pastSelfCreateInFlight.contains(localId) else { return }
        pastSelfCreateInFlight.insert(localId)
        // #37 完整修复：创建与重试都带同一个稳定 client_req（创建本地行时
        // 生成、随行持久化；老行没有时现生成并落盘，之后不再变），服务端
        // 按它幂等重放，回包丢了也不造重复。
        let clientRequestId = pastSelfStore()?.ensureClientRequestId(forLocalId: localId)
        BearyAPI.shared.createPastSelfMessage(originEntryId: message.originEntryId, body: message.body, deliverOn: message.deliverOn, clientRequestId: clientRequestId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, let store = strongSelf.pastSelfStore() else { return }
                strongSelf.pastSelfCreateInFlight.remove(localId)
                switch result {
                case .success(let response):
                    strongSelf.pastSelfCreateFailedLocalIds.remove(localId)
                    if let serverRow = response.message {
                        store.replaceLocalRow(localId: localId, with: serverRow)
                        // 创建回包到了：本地已撤回过的行（replaceLocalRow 保留了
                        // revokedAtMs）即按服务端 id 补发撤回，不复活；撤回
                        // POST 失败也无妨——该行现已是服务端已知 + 已撤回态，
                        // 下次同步的撤回补推会再发一次。
                        let revoked = store.loadAll().first(where: { $0.id == serverRow.id })?.revokedAtMs != nil
                        if revoked {
                            // 撤回确认提示只给本会话正在等的这次撤回（pending 集里有
                            // 该本地 id）：几天前离线撤回的行由同步默默补推，不弹旧 toast。
                            let awaitingConfirmation = strongSelf.pastSelfPendingRevokeLocalIds.contains(localId)
                            strongSelf.pastSelfPendingRevokeLocalIds.remove(localId)
                            // r25-49：同上，补发撤回也须等服务端确认才报“已撤回”。
                            strongSelf.pastSelfPushRevoke(serverRow.id) { [weak self] in
                                guard let strongSelf = self, strongSelf.isOwnProfile else { return }
                            }
                            if awaitingConfirmation, strongSelf.isOwnProfile {
                                BearyToast.show(in: strongSelf.view, message: "已在本机撤回，等待同步")
                            }
                        }
                        if strongSelf.isOwnProfile {
                            strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                        }
                    } else if strongSelf.isOwnProfile {
                        // 成功回包无行：本地仍 localOnly，下一轮同步拉回；
                        // 先把重试态清掉，等下一轮同步（行仍显等待同步）。
                        strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                    }
                case .failure(let error):
                    // 创建失败不再静默：网络/5xx 记失败、等待态行给点按重试；
                    // 业务码拒绝不重试（行仍仅保存在本设备，见等待态文案）。
                    if strongSelf.pastSelfCreateErrorIsRetryable(error) {
                        strongSelf.pastSelfCreateFailedLocalIds.insert(localId)
                    } else {
                        strongSelf.pastSelfCreateFailedLocalIds.remove(localId)
                    }
                    if strongSelf.isOwnProfile {
                        strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                    }
                    // #37 回包丢失兜底：创建失败可能是服务端已保存、回包
                    // 丢了。再拉一次列表；若服务端已有内容全等的行，
                    // mergeServerRows 会让本地行认领服务端 id，不再重推。
                    // 拉取也失败则静默，下次同步再对齐。
                    BearyAPI.shared.fetchPastSelfMessages { [weak self] refetch in
                        DispatchQueue.main.async {
                            guard let strongSelf = self, let store = strongSelf.pastSelfStore() else { return }
                            guard case .success(let response) = refetch else { return }
                            store.mergeServerRows(response.messages ?? [])
                            if strongSelf.isOwnProfile {
                                strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                            }
                        }
                    }
                }
            }
        }
    }

    /// r25-49：撤回确认回包到了才称“已撤回”。onConfirmed 只在服务端确认后调一次
    /// （调用方据此把“已在本机撤回，等待同步”换成“已撤回”）；本会话正在等的
    /// 撤回（待确认集里有 id）由这里直接提示「已撤回」，失败明示「撤回还没同步」；
    /// 同步默默补推的不弹旧 toast。
    private func pastSelfPushRevoke(_ id: String, onConfirmed: (() -> Void)? = nil) {
        BearyAPI.shared.revokePastSelfMessage(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, let store = strongSelf.pastSelfStore() else { return }
                switch result {
                case .success:
                    // 撤回已获服务端确认：记确认，下次同步不再重发（服务端撤回
                    // 已幂等，重发无副作用、只浪费请求）；本会话正在等的这次
                    // 撤回才提示「已撤回」，同步默默补推的不弹旧 toast。
                    store.markRevokeSynced(id: id)
                    onConfirmed?()
                    if strongSelf.pastSelfPendingRevokeLocalIds.remove(id) != nil, strongSelf.isOwnProfile {
                    }
                case .failure:
                    // 撤回未获确认：本地撤回仍保留，下次同步再补推；本会话
                    // 正在等的这次撤回才明示，不静默。
                    if strongSelf.pastSelfPendingRevokeLocalIds.remove(id) != nil, strongSelf.isOwnProfile {
                        BearyToast.show(in: strongSelf.view, message: "撤回还没同步，之后会自动再试")
                    }
                }
            }
        }
    }

    // MARK: 批 D —— 随机漫步

    @objc private func randomContentTapped() {
        // 随机漫步闪退修复：点按时不再直接传 currentWalkEntry。卡片在语料刷新、
        // 删除、可见性翻转后可能已不在当前可见池里（renderRandom 的隐藏分支
        // 旧代码不清空 currentWalkEntry，旧篇仍可被点按传进详情）；此处按 id
        // 在当前可见池里复核一次，池里没有、id 为空、占位篇一律不进详情，
        // 而是就地重抽一张（池空则藏卡 + toast），绝不把过期模型传给详情。
        guard let entry = currentWalkEntry,
              let entryId = entry.id, !entryId.isEmpty,
              entry.placeholder != true else {
            currentWalkEntry = nil
            return
        }
        let pool = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard let fresh = pool.first(where: { $0.id == entryId }) else {
            // 旧篇已不在池里（已删 / 翻回私密 / 语料已换目标）：不进详情，
            // 就地按现行口径重抽，池空则藏卡并明示，不静默无反应。
            if let next = BearyProfilePersonalLogic.randomEntry(pool: pool, excludingId: lastWalkId) ?? pool.first {
                currentWalkEntry = next
                lastWalkId = next.id
                renderRandom(visible: pool)
                // 随机卡内容换了高度：只重算表头脚部高度钉住旧值（与
                // thisDay 展开同款），须一并重算脚部。
                pastSelfRefreshLayout()
            } else {
                currentWalkEntry = nil
                randomCard.isHidden = true
                pastSelfRefreshLayout()
                BearyToast.show(in: view, message: "这篇日记已不存在")
            }
            return
        }
        currentWalkEntry = fresh
        onOpenEntry?(fresh)
    }

    @objc private func randomShuffleTapped() {
        let pool = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard !pool.isEmpty else {
            // 池空：旧代码静默返回、无任何提示；明示并藏卡，不留旧篇空壳。
            BearyToast.show(in: view, message: "这里还没有日记")
            renderRandom(visible: pool)
            // 藏卡改了脚部高度，一并重算脚部（同下换篇过渡）。
            pastSelfRefreshLayout()
            return
        }
        if pool.count <= 1 {
            // 单篇池换不出新篇：保留当前卡、明示原因，不跳空卡、不假装换了一篇。
            BearyToast.show(in: view, message: "这里只有一篇")
            return
        }
        guard let next = BearyProfilePersonalLogic.randomEntry(pool: pool, excludingId: currentWalkEntry?.id) else { return }
        currentWalkEntry = next
        lastWalkId = next.id
        animateRandomSwap(to: next)
        if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }
    }

    /// 换篇内容过渡：新篇在原卡内 0.18 秒淡变（0.09 淡出换文 + 0.09 淡入），
    /// 按钮本身的按压反馈不动（bearyAddPressFeedback 已接在按钮上）。
    /// 以目标篇 id 为令牌：连续点按改写令牌，旧过渡完成时凭令牌丢弃，
    /// beginFromCurrentState 让新过渡从当前呈现态接手，随时可打断、不串内容。
    private func animateRandomSwap(to entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else {
            renderRandom(visible: BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend))
            pastSelfRefreshLayout()
            return
        }
        randomWalkSwapEntryId = entryId
        guard !UIAccessibility.isReduceMotionEnabled, randomContentStack.window != nil else {
            applyRandomEntryContent(entry)
            randomContentStack.alpha = 1
            // 直换路径：内容已换，脚部高度须立即重算（无淡变遮挡）。
            pastSelfRefreshLayout()
            randomWalkSwapEntryId = nil
            return
        }
        UIView.animate(withDuration: 0.09, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.randomContentStack.alpha = 0
        }, completion: { [weak self] _ in
            guard let self = self, self.randomWalkSwapEntryId == entryId else { return }
            self.applyRandomEntryContent(entry)
            // 淡出间隙（卡片正不可见）：新内容已落位、旧脚部高度仍钉着
            // 上一篇的量——此时重算脚部，高度变化不露在用户眼前，
            // 再淡入新篇；否则多余高度会被最低吸附的词行区吃掉，
            // 在词汇指纹卡内留出异常空隙。
            self.pastSelfRefreshLayout()
            UIView.animate(withDuration: 0.09, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
                self.randomContentStack.alpha = 1
            }, completion: { [weak self] _ in
                guard let self = self, self.randomWalkSwapEntryId == entryId else { return }
                self.randomWalkSwapEntryId = nil
            })
        })
    }

    /// 随机卡内容赋值（日期 / 标题 / 正文三行）：换篇过渡与直接渲染共用，
    /// 直接渲染（语料刷新、切号复位等）不走淡变，见 renderRandom。
    /// 模块卡标签行（卡片 refreshTagsRow 同款）：清旧 chips 后按 tags 重建；
    /// 无标签时隐藏整行并停用定高约束，不占位。chip 点按进标签聚合页。
    private func refreshModuleTagsRow(scrollView: UIScrollView, stack: UIStackView, heightConstraint: NSLayoutConstraint, tags: [String]?) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let tags = tags, !tags.isEmpty else {
            scrollView.isHidden = true
            heightConstraint.isActive = false
            return
        }
        for tag in tags {
            let chip = UIButton(type: .system)
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.setTitle("#" + tag, for: .normal)
            chip.titleLabel?.font = BearyDynamicType.secondaryFont()
            chip.setTitleColor(BearyColors.ink, for: .normal)
            chip.backgroundColor = BearyColors.surface2
            chip.layer.cornerRadius = 14 // beary-lint: allow —— 药丸圆角＝高一半（28/2），BearyCorners 例外档
            chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10) // beary-lint: allow —— 与卡片标签 chip 同值（10pt 内边距），改 token 会与卡片不一致
            chip.heightAnchor.constraint(equalToConstant: 28).isActive = true
            chip.addTarget(self, action: #selector(moduleTagChipTapped(_:)), for: .touchUpInside)
            chip.accessibilityLabel = String(format: NSLocalizedString("diary_card.tag_chip_a11y", comment: ""), tag)
            stack.addArrangedSubview(chip)
        }
        scrollView.isHidden = false
        heightConstraint.isActive = true
    }

    /// 模块卡标签 chip 点按（卡片 tagChipTapped 同款）：去 “#” 后进标签聚合页。
    @objc private func moduleTagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onOpenTag?(tag)
    }

    private func applyRandomEntryContent(_ entry: Entry) {
        var meta = personalDateString(timestampMs: entry.createdAt)
        if isOwnProfile {
            // 可见性三档实标（与那年今日主卡同口径，不再用公开／私密二值）。
            meta += " · " + BearyVisibility.title(for: BearyVisibility.current(for: entry))
        }
        randomMetaLabel.text = meta
        // 空标题时整行标题不渲染（同那年今日主卡；不再用摘要回退充当标题）。
        let randomTitle = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        randomTitleLabel.attributedText = randomTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: randomTitle, font: randomTitleLabel.font, color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        randomTitleLabel.isHidden = randomTitle.isEmpty
        if randomTitle.isEmpty {
            randomTitleGIFOverlay.clear()
        } else {
            randomTitleGIFOverlay.attach(to: randomTitleLabel, gifKeys: entry.images ?? [])
        }
        let body = personalExcerptAttributed(entry: entry, limit: 120, font: randomBodyLabel.font)
        randomBodyLabel.attributedText = body
        randomBodyLabel.isHidden = body.length == 0
        randomBodyGIFOverlay.attach(to: randomBodyLabel, gifKeys: entry.images ?? [])
        refreshModuleTagsRow(scrollView: randomTagsScrollView, stack: randomTagsStack, heightConstraint: randomTagsHeightConstraint, tags: entry.tags)
    }

    private func renderRandom(visible: [Entry]) {
        guard !visible.isEmpty else {
            // 卡片隐藏时必须同步清空当前条目：旧代码只藏卡不清空，
            // 隐藏后的旧篇仍留在 currentWalkEntry 里，可被点按传进详情。
            currentWalkEntry = nil
            randomCard.isHidden = true
            return
        }
        randomCard.isHidden = false
        if let current = currentWalkEntry, visible.contains(where: { $0.id == current.id }) {
            // 语料刷新后当前卡仍在池内：保留，不在用户眼皮底下换卡。
        } else if let next = BearyProfilePersonalLogic.randomEntry(pool: visible, excludingId: lastWalkId) ?? visible.first {
            currentWalkEntry = next
            lastWalkId = next.id
        } else {
            // 同上：隐藏分支必须清空当前条目，防旧篇残留后被点按。
            currentWalkEntry = nil
            randomCard.isHidden = true
            return
        }
        guard let entry = currentWalkEntry else {
            randomCard.isHidden = true
            return
        }
        // 直接渲染路径（语料刷新、切号复位、卡片点按重抽）：立即赋值、不淡变；
        // 若此前有换篇过渡在途，令牌清零使其完成回调丢弃、不再覆写此处内容，
        // alpha 归 1 防止过渡半途的淡出态残留。
        randomWalkSwapEntryId = nil
        applyRandomEntryContent(entry)
        randomContentStack.alpha = 1
    }

    // MARK: 批 D —— 年度回顾入口

    @objc private func yearReviewTapped() {
        openYearReview()
    }

    private func renderYear(visible: [Entry]) {
        // 只本人可见；今年 0 篇时整卡隐藏（年报入口对着空年没有意义）。
        guard isOwnProfile else {
            yearCard.isHidden = true
            return
        }
        let year = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: visible, year: year, calendar: BearyBeijingDay.deviceCalendar)
        guard !yearEntries.isEmpty else {
            yearCard.isHidden = true
            return
        }
        yearCard.isHidden = false
        var writtenDays = Set<Date>()
        for entry in visible {
            if let createdAt = entry.createdAt,
               let dayStart = BearyProfilePersonalLogic.startOfDay(for: createdAt, calendar: Self.beijingCalendar) {
                writtenDays.insert(dayStart)
            }
        }
        let streak = BearyProfilePersonalLogic.currentStreak(from: Date(), writtenDays: writtenDays, calendar: Self.beijingCalendar)
        yearSummaryLabel.text = "今年已写 \(yearEntries.count) 篇 · 连续 \(streak) 天"
        yearCard.accessibilityLabel = "\(year) 年度回顾"
    }


    /// 个人页磁盘快照桶（与广场 BearyFeedCache 同口径）：本人页沿用
    /// "\(uid)"（旧文件继续可用）；他人页按目标分桶 "\(uid)_t\(targetId)"，
    /// 观看者与目标双隔离；快照只补空槽，网络已回包的 tab 不用旧快照回写。
    /// handle 目标在资料解析前目标未知，先回本人桶，应用时凭目标核对丢弃。
    private func profileCacheBucket() -> String? {
        guard let uid = SessionManager.shared.currentUser?.id else { return nil }
        return "\(uid)"
    }


    // MARK: - r17-C7：统计卡磁盘快照（冷开先显上次数字）

    /// 冷开先显快照：只在语料尚未到齐时贴；语料已到齐则新数据为准。
    private func loadStatsSnapshot() {
        guard isOwnProfile, let bucket = profileCacheBucket(),
              let accountId = SessionManager.shared.currentUser?.id else { return }
        BearyProfileStatsCache.load(bucket: bucket, accountId: accountId, sessionGeneration: SessionManager.shared.currentSessionGeneration) { [weak self] snap in
            guard let self = self, let snap = snap else { return }
            guard !self.modulesCorpusComplete else { return }
            self.applyStatsSnapshot(snap)
        }
    }

    private func applyStatsSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard isOwnProfile else { return }
        cachedStatsSnapshot = snap
        showingCachedStats = true
        lastBeijingDateRendered = snap.beijingDate
        lastDeviceDateRendered = snap.deviceDate ?? Self.deviceDateString(from: Date())
        renderStatsFromSnapshot(snap)
        renderYearFromSnapshot(snap)
        renderHeatmapFromSnapshot(snap)
        // 那年今天只在快照日期仍是今天（查看设备时区）时才贴；跨日后不贴旧日，等新语料。
        // 旧快照无 deviceDate 时按 beijingDate 回退（过渡期，行为与之前一致）。
        let thisDayValid: Bool
        if let deviceDate = snap.deviceDate {
            thisDayValid = deviceDate == Self.deviceDateString(from: Date())
        } else {
            thisDayValid = snap.beijingDate == Self.beijingDateString(from: Date())
        }
        if thisDayValid {
            renderThisDayFromSnapshot(snap)
        } else {
            thisDayCard.isHidden = true
            thisDayMainEntry = nil
        }
        // 随机卡与过去的自己送达卡需要语料池，快照不渲染；重试行此时不显（刷新在途）。
        // 卡片默认可见，不显式藏会在快照首屏带出空卡。
        randomCard.isHidden = true
        pastSelfDeliveryCard.isHidden = true
        modulesRetryRow.isHidden = true
        let anyVisible = [statsCard, thisDayCard, yearCard].contains { !$0.isHidden }
        let modulesWasHidden = modulesContainer.isHidden
        modulesContainer.isHidden = !anyVisible
        modulesHeightConstraint.isActive = !anyVisible
        if headerWidthValue > 0 {
            layoutHeaderForced(widthValue: headerWidthValue)
        }
        refreshFooter()
        fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
    }

    /// 快照渲染热力图：按日计数直接画；无计数（旧快照／无 dated 篇）时藏卡，
    /// 与 renderHeatmap(visible:) 空语料口径一致；新语料到齐后重画。
    private func renderHeatmapFromSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard !snap.dayCounts.isEmpty else {
            heatmapView.isHidden = true
            return
        }
        heatmapView.isHidden = false
        heatmapView.configure(dayCounts: snap.dayCounts, earliestMs: snap.earliestMs)
    }

    /// 快照渲染统计数字（不含词汇指纹：词行须等新语料重算，快照不带词表，先藏，不留旧年词）。
    private func renderStatsFromSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard snap.total > 0 else {
            statsCard.isHidden = true
            statsWordprintYear = nil
            return
        }
        let stats = BearyProfilePersonalLogic.WritingStats(
            total: snap.total,
            totalChars: snap.totalChars,
            bestSlotStartHour: snap.bestSlotStartHour,
            currentStreakDays: snap.currentStreakDays,
            topMoodKey: snap.topMoodKey,
            topWeatherKey: snap.topWeatherKey
        )
        applyStatsLabels(stats)
        statsWordprintView.isHidden = true
        statsWordprintYear = nil
    }

    /// 快照渲染年度回顾入口（今年篇数取年度分组，连续天数取统计 streak，与 renderYear 同源）。
    private func renderYearFromSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard isOwnProfile else {
            yearCard.isHidden = true
            return
        }
        let year = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let count = snap.yearCounts["\(year)"] ?? 0
        guard count > 0 else {
            yearCard.isHidden = true
            return
        }
        yearCard.isHidden = false
        yearSummaryLabel.text = "今年已写 \(count) 篇 · 连续 \(snap.currentStreakDays) 天"
        yearCard.accessibilityLabel = "\(year) 年度回顾"
    }

    /// 快照渲染那年今日：条目来自快照（带 ID 与正文），“今天”按查看设备时区；
    /// 展开行点按经 thisDayEntryTapped 回落快照条目（语料未到齐时 modulesCorpus 里还没有它）。
    private func renderThisDayFromSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard snap.thisDayEntries.isEmpty == false else {
            thisDayCard.isHidden = true
            thisDayMainEntry = nil
            return
        }
        renderThisDayWithEntries(visible: snap.thisDayEntries, today: Date(), calendar: BearyBeijingDay.deviceCalendar)
    }

    /// 语料到齐才覆盖：只在末页不足 50 的到齐分支调用；失败 / 部分语料
    /// 分支（含末页游标缺失的截断语料）不调，不拿半截聚合覆盖已确认的快照。
    private func saveStatsSnapshotIfNeeded(entries: [Entry]) {
        guard isOwnProfile, let bucket = profileCacheBucket(),
              let accountId = SessionManager.shared.currentUser?.id else { return }
        let visible = BearyProfilePersonalLogic.visibleEntries(entries, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        let stats = BearyProfilePersonalLogic.writingStats(entries: visible, now: Date(), calendar: Self.beijingCalendar)
        // 那年今日快照条目：今天按查看设备时区，各篇按各篇时区（v28 §二）。
        let history = BearyProfilePersonalLogic.thisDayInHistory(entries: visible, today: Date(), calendar: BearyBeijingDay.deviceCalendar)
        var yearCounts: [String: Int] = [:]
        for entry in visible {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            // 年份计数按各篇自身时区（与 renderYear 的 yearEntries 同口径）。
            let year = entry.diaryCalendar.component(.year, from: date)
            yearCounts["\(year)", default: 0] += 1
        }
        let snap = BearyProfileStatsCache.Snapshot(
            savedAt: Date().timeIntervalSince1970,
            accountId: accountId,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            beijingDate: Self.beijingDateString(from: Date()),
            deviceDate: Self.deviceDateString(from: Date()),
            total: stats.total,
            totalChars: stats.totalChars,
            bestSlotStartHour: stats.bestSlotStartHour,
            currentStreakDays: stats.currentStreakDays,
            topMoodKey: stats.topMoodKey,
            topWeatherKey: stats.topWeatherKey,
            yearCounts: yearCounts,
            thisDayYear: history?.year,
            thisDayEntries: history?.entries ?? [],
            dayCounts: BearyHeatmapView.allDayCounts(from: visible),
            earliestMs: visible.compactMap({ $0.createdAt }).min()
        )
        BearyProfileStatsCache.save(bucket: bucket, snapshot: snap)
    }

    /// 跨日复核（北京时间 + 查看设备时区）：系统跨日通知、回前台、回到本页时都调。
    /// 统计数字本身不按日失效，只「那年今天」换日——旧卡先藏、重拉新语料，
    /// 新语料到齐后 renderModules 按新日期重算；统计数字在重拉期间继续显旧值。
    /// 那年今天锚点走查看设备时区，故设备日期换日同样触发（北京日期未换也触发）。
    @objc private func handleBeijingDayRollover() {
        checkBeijingDayRollover()
    }

    private func checkBeijingDayRollover() {
        let todayBeijing = Self.beijingDateString(from: Date())
        let todayDevice = Self.deviceDateString(from: Date())
        let beijingChanged = lastBeijingDateRendered.map { $0 != todayBeijing } ?? false
        let deviceChanged = lastDeviceDateRendered.map { $0 != todayDevice } ?? false
        lastBeijingDateRendered = todayBeijing
        lastDeviceDateRendered = todayDevice
        guard beijingChanged || deviceChanged else { return }
        thisDayCard.isHidden = true
        thisDayMainEntry = nil
        cachedStatsSnapshot = nil
        scheduleModulesRefresh()
    }

    /// 图片排版切档：重载各行，configure 按新档排版图片区（行高走静态估算重算）。
    @objc private func handleImageLayoutChanged() {
        refreshFooter()
    }

    /// 账号切换：清旧页面模型、在途快照失效。容器在账号变化时重建本页
    /// （rebuildProfileVC），本处只做本页内的代次失效与语料清空兜底；
    /// 模块语料按新账号重拉。
    @objc private func handleProfileUserChanged() {
        guard isViewLoaded else { return }
        // 切号即推模块语料代次，在途旧请求回包凭代次丢弃（见各回包守卫）；
        // 旧模块分页不再写回。
        modulesGeneration += 1
        modulesCorpus = []
        modulesCorpusComplete = false
        modulesCorpusPartial = false
        modulesLoadFailed = false
        currentWalkEntry = nil
        lastWalkId = nil
        thisDayExpanded = false
        renderModules()
        refreshFooter()
        scheduleModulesRefresh()
    }


    /// 详情打开时记下该篇相对视口的位置：日记列表已撤，无行可锚，恒返回 nil
    /// （关闭时不恢复，保留签名只为容器调用点不动）。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        return nil
    }


    /// 照片墙来源的详情返回锚点：问照片页要该篇首张照片的视口位置；
    /// 照片页不在栈上时返回 nil（关闭时不恢复）。
    func photosDetailReturnAnchor(for entryId: String) -> CGFloat? {
        presentedPhotosVC?.detailReturnAnchor(for: entryId)
    }

    /// 照片墙来源的详情关闭恢复：把该篇首张照片放回打开时的视口位置。
    func restorePhotosDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        presentedPhotosVC?.restoreDetailReturnAnchor(entryId: entryId, viewportOffset: viewportOffset)
    }

    /// 详情关闭时把该篇放回打开时的视口位置：日记列表已撤，无行可恢复——no-op
    /// （保留签名只为容器调用点不动）。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
    }


    // MARK: - 模块层装配

    /// 批 E 挪位：地图入口行内约束（图标/文案/箭头/热区）只激活一次；
    /// 行本身在 refreshFooter 里逐次重设 frame 并换进新脚部容器。
    private var mapEntryInternalConstraintsActivated = false

    /// 模块层装配（本页唯一“脚部”）：模块组 → 照片墙 → 地图行，顺序与旧脚部一致；
    /// 状态脚部（加载／空态／失败）已随日记列表撤掉，失败态由模块重试行承载。
    private func refreshFooter() {
        guard isViewLoaded, viewerUserIdValue != nil else { return }
        let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
        guard footerWidth > 0 else { return }
        let photosView = makePhotosFooterView()
        if !mapEntryInternalConstraintsActivated {
            mapEntryRow.addSubview(mapEntryIconView)
            mapEntryRow.addSubview(mapEntryLabel)
            mapEntryRow.addSubview(mapEntryChevronView)
            mapEntryRow.addSubview(mapEntryButton)
            NSLayoutConstraint.activate([
                mapEntryIconView.leadingAnchor.constraint(equalTo: mapEntryRow.leadingAnchor, constant: 14),
                mapEntryIconView.centerYAnchor.constraint(equalTo: mapEntryRow.centerYAnchor),
                mapEntryIconView.widthAnchor.constraint(equalToConstant: 20),
                mapEntryIconView.heightAnchor.constraint(equalToConstant: 20),
                mapEntryLabel.leadingAnchor.constraint(equalTo: mapEntryIconView.trailingAnchor, constant: 10),
                mapEntryLabel.centerYAnchor.constraint(equalTo: mapEntryRow.centerYAnchor),
                mapEntryChevronView.trailingAnchor.constraint(equalTo: mapEntryRow.trailingAnchor, constant: -14),
                mapEntryChevronView.centerYAnchor.constraint(equalTo: mapEntryRow.centerYAnchor),
                mapEntryChevronView.widthAnchor.constraint(equalToConstant: 16),
                mapEntryChevronView.heightAnchor.constraint(equalToConstant: 16),
                mapEntryButton.topAnchor.constraint(equalTo: mapEntryRow.topAnchor),
                mapEntryButton.leadingAnchor.constraint(equalTo: mapEntryRow.leadingAnchor),
                mapEntryButton.trailingAnchor.constraint(equalTo: mapEntryRow.trailingAnchor),
                mapEntryButton.bottomAnchor.constraint(equalTo: mapEntryRow.bottomAnchor),
            ])
            mapEntryInternalConstraintsActivated = true
        }
        // 脚部用 frame 落位（与照片区同机制）：行自身走 frame，
        // 行内子视图仍走上面一次激活的约束（按行 bounds 排布）。
        mapEntryRow.translatesAutoresizingMaskIntoConstraints = true
        layoutModuleLayer(photosView: photosView, footerWidth: footerWidth)
        // 审计-个人页设置：照片墙首次出现补与空态同款 0.26s 淡入（只淡照片区
        // 本身，不整层淡入；缓存视图复用时签名不变不重播；模块组淡入已由
        // renderModules 的 fadeInViewIfAppearing 覆盖，本处不重复加）。
        if let photosView = photosView, cachedPhotosFooterSignature != lastPhotosFooterFadeSignature,
           UIAccessibility.isReduceMotionEnabled == false {
            lastPhotosFooterFadeSignature = cachedPhotosFooterSignature
            photosView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                photosView.alpha = 1
            })
        }
    }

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
    private lazy var moduleScrollView: UIScrollView = {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.backgroundColor = BearyColors.bg
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false
        scroll.addSubview(moduleContentView)
        return scroll
    }()

    private let moduleContentView = UIView()

    private lazy var moduleLeadingConstraint: NSLayoutConstraint = moduleScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    private lazy var moduleTrailingConstraint: NSLayoutConstraint = moduleScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    private lazy var moduleCenterXConstraint: NSLayoutConstraint = moduleScrollView.centerXAnchor.constraint(equalTo: view.centerXAnchor)
    private lazy var moduleWidthConstraint: NSLayoutConstraint = moduleScrollView.widthAnchor.constraint(equalToConstant: 600)


    /// 模块页搭建：页眉（齿轮）＋模块滚动层。抽屉手势已随日记列表一起撤掉，
    /// 模块层即本页本身，不再藏在日记层之下；模块栈约束与卡片搭建一次落位。
    private func buildModulesPage() {
        view.addSubview(pageHeaderView)
        pageHeaderView.addSubview(gearButton)
        NSLayoutConstraint.activate([
            pageHeaderView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            pageHeaderLeadingConstraint,
            pageHeaderTrailingConstraint,
            pageHeaderView.heightAnchor.constraint(equalToConstant: 44),
        ])
        NSLayoutConstraint.activate([
            gearButton.trailingAnchor.constraint(equalTo: pageHeaderView.trailingAnchor, constant: -16),
            gearButton.centerYAnchor.constraint(equalTo: pageHeaderView.centerYAnchor),
        ])
        view.addSubview(moduleScrollView)
        NSLayoutConstraint.activate([
            moduleScrollView.topAnchor.constraint(equalTo: pageHeaderView.bottomAnchor),
            moduleLeadingConstraint,
            moduleTrailingConstraint,
            moduleScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        updateModuleScrollInsets()
        modulesContainer.addSubview(modulesStack)
        NSLayoutConstraint.activate([
            modulesStack.topAnchor.constraint(equalTo: modulesContainer.topAnchor),
            modulesStack.leadingAnchor.constraint(equalTo: modulesContainer.leadingAnchor),
            modulesStack.trailingAnchor.constraint(equalTo: modulesContainer.trailingAnchor),
            modulesStack.bottomAnchor.constraint(equalTo: modulesContainer.bottomAnchor),
        ])
        buildPersonalModuleCards()
    }

    /// 模块滚动层内边距：底按底栏口径（与旧抽屉铬同值），顶为 0（页眉在滚动层之外）。
    private func updateModuleScrollInsets() {
        let bottom = BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        if moduleScrollView.contentInset.top != 0 || moduleScrollView.contentInset.bottom != bottom {
            moduleScrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
            moduleScrollView.scrollIndicatorInsets = moduleScrollView.contentInset
        }
    }

    /// 模块层装配（refreshFooter 调）：
    /// 本人页的模块组／照片区／地图行改装进模块层，与脚部同几何
    /// （模块宽、16 间隔、入口行 12＋48、状态脚部不进模块层）；
    /// 地图行内约束已由 refreshFooter 在本轮先行激活。
    private func layoutModuleLayer(photosView: UIView?, footerWidth: CGFloat) {
        guard footerWidth > 0 else { return }
        // 模块约束先关掉再重建（与脚部同款，免得残留）。
        modulesFooterTopConstraint?.isActive = false
        modulesFooterLeadingConstraint?.isActive = false
        modulesFooterWidthConstraint?.isActive = false
        modulesFooterHeightConstraint?.isActive = false
        moduleContentView.subviews.forEach { $0.removeFromSuperview() }
        var totalHeight: CGFloat = 0
        if !modulesContainer.isHidden {
            let modulesWidth = isDesktopColumn ? footerWidth : max(footerWidth - 32, 0)
            let modulesX = (footerWidth - modulesWidth) / 2
            moduleContentView.addSubview(modulesContainer)
            let modulesHeight = modulesContainer.systemLayoutSizeFitting(
                CGSize(width: modulesWidth, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
            modulesFooterTopConstraint = modulesContainer.topAnchor.constraint(equalTo: moduleContentView.topAnchor)
            modulesFooterLeadingConstraint = modulesContainer.leadingAnchor.constraint(equalTo: moduleContentView.leadingAnchor, constant: modulesX)
            modulesFooterWidthConstraint = modulesContainer.widthAnchor.constraint(equalToConstant: modulesWidth)
            modulesFooterHeightConstraint = modulesContainer.heightAnchor.constraint(equalToConstant: modulesHeight)
            NSLayoutConstraint.activate([
                modulesFooterTopConstraint!,
                modulesFooterLeadingConstraint!,
                modulesFooterWidthConstraint!,
                modulesFooterHeightConstraint!,
            ])
            modulesContainer.frame = CGRect(x: modulesX, y: 0, width: modulesWidth, height: modulesHeight)
            totalHeight += modulesHeight
        }
        if let photosView = photosView {
            let photosY = totalHeight > 0 ? totalHeight + 16 : 0
            photosView.frame = CGRect(x: 0, y: photosY, width: footerWidth, height: photosView.frame.height)
            moduleContentView.addSubview(photosView)
            totalHeight = photosY + photosView.frame.height
        }
        mapEntryRow.frame = CGRect(x: 20, y: totalHeight + 12, width: max(footerWidth - 40, 0), height: 48)
        moduleContentView.addSubview(mapEntryRow)
        totalHeight += 12 + 48
        moduleContentView.frame = CGRect(x: 0, y: 0, width: footerWidth, height: totalHeight)
        moduleScrollView.contentSize = CGSize(width: footerWidth, height: totalHeight + 16)
    }

    /// 日记是否滑到底（内容底 ≤ 视口底，留 8pt 容差）：到底时下箭头出现。

    /// 抽屉位移落位：日记层平移；吸顶按打开进度淡出
    /// （收起时不动，收起完成回调里由滚动回调重算）。

    // ===== 模块区底部开口（2026-11-30 Li 定）=====
    /// 批 C 照片区：标题“照片”+ 右上角“更多照片 ›”（官方 icon_chevron_right），
    /// 下方 3 列 × 2 行 6 张墙（圆角 12、间距 8、边距 20，与预览同几何）。
    /// 无图时回 nil——整区不出现，不留空标题。墙点按直进大图灯箱（见
    /// presentPhotosLightbox），“更多照片”进全量照片页。
    private func makePhotosFooterView() -> UIView? {
        let wall = photosWallItems
        guard !wall.isEmpty else {
            cachedPhotosFooterView = nil
            cachedPhotosFooterSignature = nil
            return nil
        }
        let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
        guard footerWidth > 0 else { return cachedPhotosFooterView }
        let totalCount = photoWallPhotosValue.count
        // 112：签名须含字号档，否则字号变化后 refreshFooter() 仍命中旧缓存、
        // 旧拟合高度原样返回；宽度保持在末尾，列宽后缀守卫（viewDidLayoutSubviews）口径不动。
        let signature = wall.map { $0.imageKey }.joined(separator: ",") + "|n\(totalCount)|c\(traitCollection.preferredContentSizeCategory.rawValue)|w\(Int(footerWidth))"
        if let cachedView = cachedPhotosFooterView, cachedPhotosFooterSignature == signature {
            return cachedView
        }
        let container = UIView()
        container.backgroundColor = BearyColors.bg
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.titleBoldFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = "照片"
        let moreButton = BearyHit44Button(type: .custom)
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.setTitle("更多", for: .normal)
        moreButton.setTitleColor(BearyColors.gray, for: .normal)
        moreButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        moreButton.titleLabel?.adjustsFontForContentSizeCategory = true
        moreButton.setImage(BearyIconImages.image(named: "icon_chevron_right", pointSize: 14), for: .normal)
        moreButton.tintColor = BearyColors.gray
        moreButton.semanticContentAttribute = .forceRightToLeft
        moreButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 2)
        moreButton.addTarget(self, action: #selector(morePhotosButtonTapped), for: .touchUpInside)
        moreButton.bearyAddPressFeedback()
        // 展示审计 G2-07：照片总数 ≤6 时墙已展示全部，「更多」钮隐藏
        //（点进全量页看到的与墙上完全一致）；超过 6 张才显示。
        moreButton.isHidden = totalCount <= 6
        container.addSubview(titleLabel)
        container.addSubview(moreButton)
        // 40 + 16 = 56：左右各 20 边距＋两道 8 间距；footerWidth 已回退且守卫 > 0，备用宽不触发。
        let cellSide = bearyGridSide(width: footerWidth, fallbackWidth: moduleScrollView.bounds.width, horizontalDeduction: 40 + 16)
        var gridRows: [UIStackView] = []
        for rowIndex in 0..<2 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.spacing = 8
            // 不用 fillEqually：墙不足 6 张时末行隐藏格会被拉伸成整行宽；
            // .fill + 每格固定宽，末行缺格处自然留空、左对齐。
            rowStack.distribution = .fill
            for colIndex in 0..<3 {
                let photoIndex = rowIndex * 3 + colIndex
                let photoButton = UIButton(type: .custom)
                photoButton.translatesAutoresizingMaskIntoConstraints = false
                photoButton.backgroundColor = BearyColors.surface2
                photoButton.layer.cornerRadius = 12
                photoButton.clipsToBounds = true
                photoButton.imageView?.contentMode = .scaleAspectFill
                photoButton.imageView?.clipsToBounds = true
                photoButton.tag = photoIndex
                // 第三轮第 7 项：失败格文案字号（成功格标题恒为空，不受影响）。
                photoButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
                photoButton.titleLabel?.adjustsFontForContentSizeCategory = true
                photoButton.setTitleColor(BearyColors.gray, for: .normal)
                photoButton.addTarget(self, action: #selector(photosWallButtonTapped(_:)), for: .touchUpInside)
                // 个人页照片墙：长按不给按压效果、不变暗。长按即按住不放的
                // touchDown，与点按走同一条按压路径（bearyAddPressFeedback 的
                // touchDown 缩 .84 + 系统 highlighted 压暗），无法只在长按时
                // 单独关掉；故墙上照片钮不挂按压反馈，只关掉系统高亮压暗。
                // 点按进灯箱的 touchUpInside 不动。（2026-11-19 震动精简：
                // 点按轻震去掉）
                photoButton.adjustsImageWhenHighlighted = false
                if photoIndex < wall.count {
                    let imageKey = wall[photoIndex].imageKey
                    if let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) {
                        // 缓存优先：同桶内存／磁盘里已有最新缩略图时先同步画出，
                        // 仍走下面异步加载做后台刷新。
                        if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: cellSide * UIScreen.main.scale) {
                            photoButton.setImage(cached, for: .normal)
                            photoButton.setTitle(nil, for: .normal)
                            photosWallFailedKeys.remove(imageKey)
                        }
                        // 第三轮第 7 项：加载失败不再只剩底色——格内显“重试”文案，
                        // 点按只重拉该格（见 photosWallButtonTapped 失败分支）。
                        BearyImageLoader.shared.load(url: url, downsampleToWidth: cellSide * UIScreen.main.scale) { [weak self, weak photoButton] imageValue in
                            if let imageValue = imageValue {
                                photoButton?.setImage(imageValue, for: .normal)
                                photoButton?.setTitle(nil, for: .normal)
                                self?.photosWallFailedKeys.remove(imageKey)
                            } else if photoButton?.image(for: .normal) == nil {
                                // 刷新失败只在无图时亮重试：已画出缓存图的不再
                                // 被一次刷新失败打回重试态（取消不回调，见 load）。
                                photoButton?.setTitle("重试", for: .normal)
                                self?.photosWallFailedKeys.insert(imageKey)
                            }
                        }
                    }
                } else {
                    photoButton.isHidden = true
                }
                NSLayoutConstraint.activate([
                    photoButton.widthAnchor.constraint(equalToConstant: cellSide),
                    photoButton.heightAnchor.constraint(equalToConstant: cellSide),
                ])
                rowStack.addArrangedSubview(photoButton)
            }
            gridRows.append(rowStack)
            container.addSubview(rowStack)
        }
        var constraints: [NSLayoutConstraint] = [
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            moreButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            moreButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            gridRows[0].topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            gridRows[0].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
        ]
        if wall.count > 3 {
            constraints += [
                gridRows[1].topAnchor.constraint(equalTo: gridRows[0].bottomAnchor, constant: 8),
                gridRows[1].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
                gridRows[1].bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            ]
        } else {
            // 第 6 轮第 5 项：1～3 张时第二行无可见照片，整行收起、行间间距归零，
            // 第一行底直接贴容器底 −8，不留 8 + 8 = 16pt 空白；4～6 张时原样。
            gridRows[1].isHidden = true
            constraints += [
                gridRows[1].topAnchor.constraint(equalTo: gridRows[0].bottomAnchor, constant: 0),
                gridRows[1].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
                gridRows[0].bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        container.frame = CGRect(x: 0, y: 0, width: footerWidth, height: 0)
        let fitted = container.systemLayoutSizeFitting(
            CGSize(width: footerWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        container.frame = CGRect(x: 0, y: 0, width: footerWidth, height: fitted.height)
        cachedPhotosFooterView = container
        cachedPhotosFooterSignature = signature
        return container
    }


    @objc private func morePhotosButtonTapped() {
        guard presentedViewController == nil else { return }
        let photosVC = BearyProfilePhotosViewController(
            authorIdValue: viewerUserIdValue,
            isOwnProfileValue: isOwnProfile,
            initialEntries: BearyProfileViewController.sortedDisplayableDiaryEntries(from: photoWallSourceEntries, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend),
            diaryHasMoreValue: !modulesCorpusComplete,
            onOpenEntryValue: { [weak self] entryValue in
                if let openFromPhotos = self?.onOpenEntryFromPhotos {
                    openFromPhotos(entryValue)
                } else {
                    self?.onOpenEntry?(entryValue)
                }
            },
            isMutualFriendValue: isMutualFriend,
            isMutualFriendProvider: { [weak self] in self?.isMutualFriend ?? false }
        )
        photosVC.modalPresentationStyle = .fullScreen
        presentedPhotosVC = photosVC
        // r17-C6：返回本页时按日记 ID 重算照片索引（删图/换图后不再显示已删的图）。
        photosVC.onRefreshEntries = { [weak self] in
            guard let self = self else { return (entries: [], hasMore: false) }
            return (
                entries: BearyProfileViewController.sortedDisplayableDiaryEntries(from: self.photoWallSourceEntries, isOwnProfile: self.isOwnProfile, isMutualFriend: self.isMutualFriend),
                hasMore: !self.modulesCorpusComplete
            )
        }
        // 全站返回手势补齐：照片页此前只有返回钮、没有左边缘右滑；改走 EdgeDismiss。
        let photosEdgeDismiss = BearyEdgeDismissController()
        photosEdgeDismiss.attach(to: photosVC)
        photosVC.transitioningDelegate = photosEdgeDismiss
        self.profileSubpageEdgeDismiss = photosEdgeDismiss
        present(photosVC, animated: BearyMotion.animated(true), completion: nil)
    }

    @objc private func photosWallButtonTapped(_ sender: UIButton) {
        // 第三轮第 7 项：失败格点按 = 只重拉该格，不进灯箱；在途格（未失败）
        // 仍走灯箱（灯箱用条目源，不依赖缩略图是否到）。
        let wall = photosWallItems
        if sender.tag < wall.count {
            let imageKey = wall[sender.tag].imageKey
            if photosWallFailedKeys.contains(imageKey),
               let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) {
                let side = sender.bounds.width > 0 ? sender.bounds.width : 100
                // 缓存优先：同桶内存／磁盘里已有最新缩略图时先同步画出，
                // 仍走下面异步加载做后台刷新。
                if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: side * UIScreen.main.scale) {
                    sender.setImage(cached, for: .normal)
                    sender.setTitle(nil, for: .normal)
                    photosWallFailedKeys.remove(imageKey)
                }
                BearyImageLoader.shared.load(url: url, downsampleToWidth: side * UIScreen.main.scale) { [weak self, weak sender] imageValue in
                    if let imageValue = imageValue {
                        sender?.setImage(imageValue, for: .normal)
                        sender?.setTitle(nil, for: .normal)
                        self?.photosWallFailedKeys.remove(imageKey)
                    } else if sender?.image(for: .normal) == nil {
                        // 刷新失败只在无图时亮重试：已画出缓存图的不再
                        // 被一次刷新失败打回重试态（取消不回调，见 load）。
                        sender?.setTitle("重试", for: .normal)
                    }
                }
                return
            }
        }
        presentPhotosLightbox(startIndex: sender.tag, originFrame: sender.convert(sender.bounds, to: nil), thumbnail: sender.currentImage)
    }

    /// 批 C：照片墙点按直进大图灯箱（全量照片、左右滑动；灯箱内“查看日记”进详情）。
    private func presentPhotosLightbox(startIndex: Int, originFrame: CGRect? = nil, thumbnail: UIImage? = nil) {
        let allPhotos = photoWallPhotosValue
        guard !allPhotos.isEmpty, startIndex >= 0, startIndex < allPhotos.count else { return }
        guard presentedViewController == nil else { return }

        var wallLiveVideos: [String: String] = [:]
        for photo in allPhotos {
            if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                wallLiveVideos[photo.imageKey] = liveKey
            }
        }
        presentImageViewer(imageKeys: allPhotos.map { $0.imageKey }, liveVideos: wallLiveVideos.isEmpty ? nil : wallLiveVideos, startIndex: startIndex, thumbnail: thumbnail, originFrame: originFrame) { [weak self] viewer in
            // 展示审计 G7-07：关场回当前照片——凭 imageKey 在实时墙里定位（后台回包重排后下标会串到别篇）；
            // 只墙上前 6 张有格，格在缓存脚部里才给矩形与焦点视图，否则返回 nil、走淡出兜底。
            // 「更多」钮是 BearyHit44Button、与照片格同级且默认 tag 0，须按类排除，免得撞上第 0 张。
            viewer.dismissOriginKeyProvider = { [weak self] _, imageKey in
                guard let self = self,
                      let flatIndex = self.photoWallPhotosValue.firstIndex(where: { $0.imageKey == imageKey }),
                      flatIndex < self.photosWallItems.count,
                      let footer = self.cachedPhotosFooterView else { return nil }
                var stack: [UIView] = [footer]
                var target: UIButton?
                while let view = stack.popLast() {
                    if let button = view as? UIButton, type(of: button) == UIButton.self,
                       button.tag == flatIndex, !button.isHidden {
                        target = button
                        break
                    }
                    stack.append(contentsOf: view.subviews)
                }
                guard let button = target else { return nil }
                return (frame: button.convert(button.bounds, to: nil), element: button)
            }
            viewer.onViewEntryAtIndex = { [weak self, weak viewer] tappedIndex in
                guard let strongSelf = self, let viewerValue = viewer else { return }
                guard tappedIndex >= 0, tappedIndex < allPhotos.count else { return }
                // 灯箱按打开时的快照建图：跳转凭快照里该图的 key 在实时墙里定位日记，
                // 不用下标读实时列表——打开期间墙重排/删图，下标会错位到别篇。
                let tappedKey = allPhotos[tappedIndex].imageKey
                let targetEntry = strongSelf.photoWallPhotosValue
                    .first(where: { $0.imageKey == tappedKey })?.entry
                    ?? allPhotos[tappedIndex].entry
                viewerValue.dismiss(animated: BearyMotion.animated(true)) {
                    strongSelf.onOpenEntry?(targetEntry)
                }
            }
        }
    }

    @objc private func openDiaryMap() {
        guard viewerUserIdValue != nil else {
            BearyToast.show(in: view, message: "主页信息还在加载，请稍后再试")
            return
        }
        let mapVC = BearyDiaryMapViewController(
            initialEntries: modulesCorpus,
            onOpenEntry: { [weak self] entry in self?.onOpenEntry?(entry) }
        )
        // 审查 G16：地图空态 CTA 经本页 onCompose 转发到容器开编辑器。
        mapVC.onCompose = { [weak self] in self?.onCompose?() }
        // C4：记下子页，详情编辑/删除/可见性变化扇到本页时再按 id 转发。
        presentedMapVC = mapVC
        if let nav = navigationController {
            // 已在导航栈内时 push 自带系统左边缘返回手势，不另接 EdgeDismiss。
            nav.pushViewController(mapVC, animated: BearyMotion.animated(true))
        } else {
            // 全站返回手势补齐：tab 个人页无导航栈时新起导航栈当根页，此前
            // 没有左边缘返回；改走 EdgeDismiss（与他人主页 modal 同款）。
            self.profileSubpageEdgeDismiss = presentFullscreenNav(root: mapVC, from: self, hidesNavigationBar: false).edgeDismiss
        }
    }

    /// 加载三件套·底部脚部：加载中 3 个跳动小圆点（0.45s 错峰 0.15s）。

    /// 未登录引导态：走统一 BearyStateView（无图标行，标题 + 动作钮），装进
    /// 模块层（原 tableFooterView 版改装进 moduleContentView，登录交给
    /// “去登录”按钮 loginButtonTapped → onRequireLogin）。
    private func showLoginRequired() {
        let container = UIView()
        let stateView = BearyStateView()
        stateView.translatesAutoresizingMaskIntoConstraints = false
        stateView.configure(kind: .login, title: BearyRepeatedCopy.loginRequired, subtitle: nil, iconName: nil, actionTitle: NSLocalizedString("common.login_action", comment: ""), onAction: { [weak self] in
            self?.loginButtonTapped()
        })
        container.addSubview(stateView)
        NSLayoutConstraint.activate([
            stateView.topAnchor.constraint(equalTo: container.topAnchor, constant: 40),
            stateView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            stateView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
        ])
        let width = headerWidthValue > 0 ? headerWidthValue : view.bounds.width
        container.frame = CGRect(x: 0, y: 0, width: width, height: 320)
        moduleContentView.subviews.forEach { $0.removeFromSuperview() }
        moduleContentView.addSubview(container)
        moduleContentView.frame = CGRect(x: 0, y: 0, width: width, height: 320)
        moduleScrollView.contentSize = CGSize(width: width, height: 320)
    }


    /// 自定义下拉指示器跟随（消息页同款）：手指行程 ×0.48 阻尼、上限 116。


    @objc private func loginButtonTapped() {
        onRequireLogin?()
    }


    /// C2：齿轮不再弹 ActionSheet，直接打开设置页（BearySettingsViewController，
    /// 容器经 onOpenAccountSettings 接线）。使用指南 / 外观切换 / 退出登录
    /// 改由设置页内入口承载，不再经本页菜单中转。
    // MARK: - 页眉动作

    @objc private func gearButtonTapped() {
        onOpenAccountSettings?()
    }


    /// 详情往返只传变化：编辑／可见性变化按 id 原地更新模块语料
    /// （照片溢出／模块语料两处模型同改；展示行只刷受影响的模块卡，
    /// 滚动位置不动；图片／可见性变了时照片墙基础重算；地图子页在
    /// 栈上时按 id 转发）。只读返回不调本方法。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id else { return }
        func patched(_ old: Entry) -> Entry {
            var copy = old
            copy.title = entry.title
            copy.content = entry.content
            copy.images = entry.images
            copy.weather = entry.weather
            // 审计 7-5：标签全量拷贝（空数组 = 清掉标签，不是忽略；编辑器回传
            // updated.tags = selectedTags，清标签时即 []）。
            copy.tags = entry.tags
            copy.locationName = entry.locationName
            copy.locationDistrict = entry.locationDistrict
            copy.locationLatitude = entry.locationLatitude
            copy.locationLongitude = entry.locationLongitude
            copy.quoteId = entry.quoteId
            copy.quote = entry.quote
            if let v = entry.publishedAt { copy.publishedAt = v }
            if let v = entry.editDeadline { copy.editDeadline = v }
            if let v = entry.isPublic { copy.isPublic = v }
            if let v = entry.visibility { copy.visibility = v }
            return copy
        }
        let inCorpus = modulesCorpus.contains(where: { $0.id == entryId })
        if inCorpus {
            modulesCorpus = modulesCorpus.map { $0.id == entryId ? patched($0) : $0 }
        }
        // 子页转发（在栈上才有，pop 后弱引用已空）。
        presentedMapVC?.applyEditedEntry(entry)
        presentedPhotosVC?.applyEditedEntry(entry)
        guard isViewLoaded, inCorpus else { return }
        renderModules()
    }

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在语料里）。
    struct ProfileDeleteRemoval {
        let modulesIndex: Int?
        let mapRemoval: BearyDiaryMapViewController.MapDeleteRemoval?
        let photosRemoval: BearyProfilePhotosViewController.PhotosDeleteRemoval?
    }

    /// 删帖同步清模型：删帖成功后立即从模块语料摘掉本篇，不只依赖随后重拉。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> ProfileDeleteRemoval {
        let modulesIndex = modulesCorpus.firstIndex(where: { $0.id == entryId })
        let mapRemoval = presentedMapVC?.removeDeletedEntry(entryId: entryId)
        let photosRemoval = presentedPhotosVC?.removeDeletedEntry(entryId: entryId)
        modulesCorpus.removeAll { $0.id == entryId }
        guard isViewLoaded else {
            return ProfileDeleteRemoval(modulesIndex: modulesIndex, mapRemoval: mapRemoval, photosRemoval: photosRemoval)
        }
        renderModules()
        return ProfileDeleteRemoval(modulesIndex: modulesIndex, mapRemoval: mapRemoval, photosRemoval: photosRemoval)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回语料（已在时不动，防重复恢复），
    /// 子页在栈上时同样按位插回，再重渲染模块。
    func restoreDeletedEntry(_ entry: Entry, removal: ProfileDeleteRemoval) {
        guard let entryId = entry.id else { return }
        if let idx = removal.modulesIndex, !modulesCorpus.contains(where: { $0.id == entryId }) {
            modulesCorpus.insert(entry, at: min(idx, modulesCorpus.count))
        }
        if let mapRemoval = removal.mapRemoval {
            presentedMapVC?.restoreDeletedEntry(entry, removal: mapRemoval)
        }
        if let photosRemoval = removal.photosRemoval {
            presentedPhotosVC?.restoreDeletedEntry(entry, removal: photosRemoval)
        }
        guard isViewLoaded else { return }
        renderModules()
    }


}


// MARK: - 个人页磁盘缓存（仅清桶：2026-12-07 头全撤后读写已删，
///
/// 旧快照文件仍由 SessionManager 在退出/401 时清掉，枚举只留清桶入口。）
enum BearyProfileCache {
    private static let filePrefix = "beary_profile_cache_"


    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.profileCache.io", qos: .utility)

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


    /// 退出清理：删掉该观看者名下所有他人页分桶（"\(viewerId)_t*"），
    /// 本人桶走既有 purge(bucket:)；在途读写凭代次失效，不重建已清文件。
    static func purgeViewerBuckets(viewerId: Int) {
        let prefix = "\(filePrefix)\(viewerId)_t"
        generationLock.lock()
        let knownBuckets = generations.keys.filter { $0.hasPrefix("\(viewerId)_t") }
        generationLock.unlock()
        for bucket in knownBuckets { bumpGeneration(for: bucket) }
        ioQueue.async {
            guard let base = FileManager.appSupportDirectory else { return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
            for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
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

// MARK: - 个人页统计卡首屏磁盘缓存（r17-C7，与 BearyProfileCache 同口径，不新增文件）
//
// 缓存最近一次完整语料算出的数字、年度分组与那年今日条目 ID（条目带正文，
// 冷开即可渲染）；只有确认到尾（末页不足 50）才覆盖，失败 / 部分语料
// （含末页游标缺失的截断语料）不写。按账号分桶，读取时校验账号 id 与会话代次
// （退出/401/换号后代次推进，旧快照弃用）；退出/401 时由 SessionManager 清桶。
// 「那年今天」按查看设备时区日期失效：快照存 deviceDate（.current），
// 冷开比对当日，跨日不贴旧日；跨 0 点停留本页时由跨日复核藏旧卡、重拉新语料。
// beijingDate 仍存（写作统计与跨日复核的北京口径）；旧快照无 deviceDate
// 时那年今天按 beijingDate 回退。
enum BearyProfileStatsCache {
    private static let filePrefix = "beary_profile_stats_cache_"

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var accountId: Int
        var sessionGeneration: Int
        /// 北京时间日期（yyyy-MM-dd，Asia/Shanghai）。
        var beijingDate: String
        /// 查看设备时区日期（yyyy-MM-dd，.current）；那年今日条目按它失效。
        /// Optional：旧快照无此字段时解码为 nil，按 beijingDate 回退。
        var deviceDate: String?
        var total: Int
        var totalChars: Int
        var bestSlotStartHour: Int?
        var currentStreakDays: Int
        var topMoodKey: String?
        var topWeatherKey: String?
        /// 年度分组：年份 → 当年篇数。
        var yearCounts: [String: Int]
        var thisDayYear: Int?
        /// 那年今日条目（最近一年，createdAt 降序；带 ID 与正文）。
        var thisDayEntries: [Entry]
        /// 热力图：按北京日计数（键与 BearyHeatmapView.counts 同款 dayKey）
        /// 与最早一篇时间戳；旧文件无此键时为空，热力图按旧口径不画。
        var dayCounts: [String: Int] = [:]
        var earliestMs: Int? = nil
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.profileStatsCache.io", qos: .utility)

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
    static func load(bucket: String, accountId: Int, sessionGeneration: Int, completion: @escaping (Snapshot?) -> Void) {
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

    static func save(bucket: String, snapshot: Snapshot) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(snapshot) else { return }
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
