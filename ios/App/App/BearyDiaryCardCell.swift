import UIKit
import Photos

// ===== BearyDiaryCardCell 共享日记卡片（B 批卡片合并）=====
// 首页 BearyFeedCell 与个人主页 BearyProfileEntryCell 的合并体，两页共用一处
// 实现。两页卡片骨架相同（2026-11-05 日记布局统一：头行独占一行——头像 40 +
// 写给行 / 标题行；其下正文栈全宽——标题 / 正文 / 折叠 / 图片条 216 / 引用卡 /
// 回应行 / 底线 1），但互动架构与若干视觉本就不同，合并时以 cardMode
// 区分，不擅自统一：
//  - 标题行对齐（Li 2026-10-27 定：两页统一 .firstBaseline，按文字基线对齐）。
//  - 互动架构：feed 模式 cell 内直发 API（回应，成功失败路径
//    就地同步）；profile 模式 cell 只转发回调（onEmoteTap
//    等），API 与就地同步归控制器（syncInteraction(entry:interactionDisabled:)）。
//  - 视觉分歧点（各保各的）：正文字号 feed 16 / profile 15；写给行字号 feed
//    12 粗体 / profile 13 常规；心情行间距 feed 3 / profile 4；折叠两模式同口径：
//    只按实测行数判定（超 6 行折叠，展示审计 G4-07，300 字门槛已去掉）；图片槽底色 feed line / profile surface2。
//  - 统一项：回应流一律 Feed 流式换行 BearyEmoteFlowView（profile 单行横滑
//    emoteScrollView 废弃）；图片失败重试一律 Feed 口径（头像/主图均有重试钮，
//    profile 主图槽位补重试）；引用卡一律共享 BearyQuoteCardView（profile
//    圆角 12→8、补左侧线，内边距与字号不动）；回应 chip 一律 BearyEmoteChipView
//    （自带 trait 重刷边框）；回应 chip 点击层与 + 钮一律
//    BearyHit44Button（视觉尺寸不变，只扩热区）。
// 必须保留的既有成果：94 包主图 9 槽位复用（两页都走槽位，复用即取消在途
// 下载）；#67 互动就地同步（两套 syncInteraction 均保留，成功与失败路径不再
// reload 换 cell）；#70 Profile 引用缩略图池化（已下沉到 BearyQuoteCardView
// 内置 thumbPool）；69 批天气 Lottie 管控（本 cell 只用静态天气图标，不碰
// 播放器）、回应先行反馈口径（只搬运、不改语义）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// 卡片模式：feed = 首页（广场），profile = 个人主页（三页签）。
/// cell 实例一生只属于一张表，mode 在创建时定死，不中途切换。

// MARK: - 日记卡片 cell（首页 F1–F13 ＋个人主页列表行合并体）

class BearyDiaryCardCell: UITableViewCell {

    let cardMode: BearyDiaryCardMode

    // MARK: 首页模式回调（cell 内直发 API，成功失败经此回传控制器）

    /// 点图片条时触发（传图片下标与被点缩略图在 window 下的矩形，控制器开图片查看器；不再进详情；矩形供关场回到原处用；另传被点缩略图已显示的 UIImage，灯箱打开先显它）。
    var onImageTapped: ((Int, CGRect?, UIImage?) -> Void)?
    /// 引用卡点按：传引用 id（容器先 fetchEntry 校验可见性再放行，私密时显占位）。
    var onQuoteSelected: ((String) -> Void)?
    /// 标签完整版（2026-11-18）：卡片上标签 chip 点按，传标签原文；容器推聚合页。
    var onTagTapped: ((String) -> Void)?
    weak var responsePicker: BearyBearResponse.Picker?
    /// 原行与主文件回读行，供控制器核对后只刷命中行。
    var onEmoteChanged: ((Entry, Entry) -> Void)?
    /// 回应行 + 号被点时转发（控制器弹出统一回应 Sheet）。
    var onEmoteAddRequested: ((BearyDiaryLock.ResponseIntent) -> Void)?
    var onRequireLogin: (() -> Void)?
    /// 回应失败后回传（控制器弹 toast）。
    var onEmoteFailed: (() -> Void)?
    /// 2026-10-31 卡片 ⋯ 菜单（时间线风格）：控制器弹 actionSheet，管理类操作
    /// （编辑／删除）走 onContextMenuEdit／onContextMenuDelete 同一路；收藏是互动，
    /// 进 ⋯ 菜单（2026-12-10 Li 定：收藏不做可见钮，只进菜单）。
    var onMoreRequested: ((Entry, UIView) -> Void)?
    /// 点头像或作者名：打开作者主页。
    var onAuthorTapped: (() -> Void)?
    /// C6 卡片上下文菜单：编辑/删除转发给控制器（容器接线到编辑器与删除确认流程）；
    /// 首页与个人主页两模式共用同一对回调（分享/收藏走 cell 内已有按钮路径）。
    var onContextMenuEdit: (() -> Void)?
    var onContextMenuDelete: (() -> Void)?
    /// 折叠切换 / 引用异步落位后，行高需重算时通知控制器 reloadRows（.none，无动画）。
    var onNeedsRowReload: (() -> Void)?
    /// L21（91 包）：仅展开/收起路径用——控制器改走 performBatchUpdates 平滑伸缩，
    /// 正文 0.22s 交叉淡入在 cell 内做；引用异步落位仍走 onNeedsRowReload。
    var onNeedsFoldAnimation: (() -> Void)?
    /// fixall-cell 6-4：回应行高变化时的控制器 batch 口径（与折叠同款）。
    /// 控制器接线后 renderEmotes(animatedLayout:) 不再在 cell 内播 flow 位移动画，
    /// 而是调本回调、由控制器 performBatchUpdates 平滑伸缩行高；未接线时
    /// （本分支单独合入前）仍走 cell 内原有 0.26s flow 位移动画，不回退为瞬变。
    /// 减动效下两种路径均为直设终值。
    var onNeedsEmoteRowAnimation: (() -> Void)?

    // MARK: 个人主页模式回调（cell 只转发，API 归控制器）

    var onEmoteTap: ((String) -> Void)?
    var onEmoteAdd: (() -> Void)?
    var onQuoteTap: (() -> Void)?
    var onFoldToggle: (() -> Void)?
    /// N7 主页图片灯箱：图片条点按回调（keys=本条图 key，index=点按位置），
    /// VC 侧复用独立文件内的 BearyEntryImageViewerViewController 全屏弹出（时间线同款）；
    /// 另传被点缩略图已显示的 UIImage，灯箱打开先显它。
    var onTapImages: (([String], Int, CGRect?, UIImage?) -> Void)?

    /// 折叠展开态按条目持久化（首页模式；滚动复用、整表刷新都不收起），与网页 __foldOpen 同口径。
    static var expandedEntryIds: Set<String> = []
    /// 引用单篇缓存（首页模式 F11）：quoteId -> 拉到的整条 Entry；失败集合避免滚动时反复重拉；
    /// 下拉刷新时由 resetQuoteFetchState 清空，失败引用在刷新后可重试。
    /// 审计 2026-11-02 第十节：按账号分桶——桶 key 为当前登录用户 id（未登录为 local），
    /// 切号即换桶，旧号缓存绝不渲染给新身份（广场组 Feed 内换桶重置另行负责，
    /// 本分桶为纵深防御：即使换桶重置漏调，旧桶也不会被新身份命中）。
    /// TTL 数值未定（须 Li 确认），本支不编造数值、不设过期时间，见 PR 未做项。
    static var quoteCacheBuckets: [String: [String: Entry]] = [:]
    static var quoteFailedIds: Set<String> = []
    static var quoteLoadingIds: Set<String> = []
    static var quoteCacheOwnerKey: String?
    /// LRU 顺序（队尾最新）；只由本文件内的 cachedQuote/storeQuote 维护，
    /// 外部直删 quoteCache 时残留的旧键在下次命中/写入时惰性清理。
    static var quoteCacheOrder: [String] = []
    static let quoteCacheLimit = 100
    /// 引用 fetch 代次：每次 resetQuoteFetchState（下拉刷新/内存警告/
    /// 换桶清空）+1。fetch 发起时捕获当时桶 + 代次，回包写缓存前双重
    /// 复核，任一不符即过期回包（审计第 5 项残留缺口：刷新清空后在途
    /// 旧请求仍可写入当前新号桶）。
    static var quoteFetchGeneration = 0

    var currentEntry: Entry?
    /// 就地同步用条目 id（首页 currentEntryIdValue 与个人主页 cellEntryId 合并为一处；
    /// 个人主页控制器以 cellEntryId 读取，故本属性为 internal，不再是原同文件 fileprivate）。
    var cellEntryId: String?
    var currentImageKeys: [String] = []
    /// 内联 GIF 覆盖层（正文＋标题各一）：按 label 实际排版贴动画 GIF，
    /// 只播可见的；长按 GIF 弹「添加表情」进我的库。
    let bodyGIFOverlay = BearyInlineGIFOverlay()
    let titleGIFOverlay = BearyInlineGIFOverlay()
    let bodyMoodOverlay = BearyInlineMoodOverlay()
    let titleMoodOverlay = BearyInlineMoodOverlay()
    var isExpanded = false
    /// 折叠溢出判定缓存（首页模式 nil = 未测）：实测超 6 行才溢出（展示审计 G4-07，300 字门槛已去掉）。
    var foldOverflow: Bool?
    /// 80 包 B12：折叠实测缓存（entryId + 宽度 + 字号 16 + 字号类别 + 字数 + 文本哈希），
    /// 跨复用命中，文本/宽度/字号类别变化即换键（审计第 27 项：字号档变了实测
    /// 行数会变，旧档结论不得复用）；超 200 条清库防无界增长。
    var foldOverflowCache: [String: Bool] = [:]
    /// 回应行当前快照（按 count 降序；chip 点选按下标取 key；成功后由服务端聚合覆盖）。
    var currentEmoteList: [EmoteCount] = []
    /// 个人主页模式 chip key 快照（与 currentEmoteList 同序，点选按下标取 key）。
    var chipKeys: [String] = []
    /// 80 包 B4-1：回应 chip 池——chip 容器留池复用，只在 key 变化时换播放器。
    /// 审计第 7 项（收窄后修）：池不再按位置下标取 chip，改按表情 key 取 chip。
    /// 旧按位复用在 count 降序变化时，会把原槽位 chip 的播放器换成另一只熊；
    /// 按 key 复用后，排序变化只是同一节点换位，计数只改文字，不重建播放器。
    var emoteChipPoolByKey: [String: BearyEmoteChipView] = [:]
    /// 回应串行提交器（首页模式，点赞/收藏同款口径）：每次点按都落地、
    /// 带代次、过期回包丢弃；在途点按只记最新意图，回包后按意图补发。
    /// 先行反馈仍立即给（贴上立即进场、摘下先播退场动画再离行）。
    let emoteSubmitter = BearyEmoteSerialSubmitter()
    /// 摘下在途的 key 集：退场动画播完前回包到达时先记结果、不抢动画中的
    /// chip，动画完再对齐或回滚（按 key 记，支持连续摘两只）。
    var emoteStagedRemovals: Set<String> = []
    /// 摘下动画在途时到达的失败回包：先记下，等动画播完、行上无其他摘下
    /// 动画时再回滚（回滚会重建 chip 行，不能抢动画中的 chip）。
    /// 新点按一旦开始新一发即清掉——新一发的回包会决定最终显示态，
    /// 旧失败不再单独回滚（否则会把新点按的先行态闪掉）。
    var emoteDeferredFailure: (key: String, added: Bool, unauthorized: Bool)?
    /// 表情 sheet 选中锁（首页模式）：选定后 140ms 内同 key 再选直接丢弃
    /// （防面板双击导致 onPick 连发两次）；不同 key 是合法意图，放行走串行提交。
    var emotePickLocked = false
    var emotePickLockedKey: String?
    /// 引用卡点按态：gone/locked 不动作；加载失败点按重试；其余一律经容器先校验再放行。
    var quoteTapId: String?
    var quoteTapGoneOrLocked = false
    var quoteTapLoadFailed = false
    /// 112：本卡当前正在等回包的 quoteId（发起卡与等待中的同 quoteId 卡同置）。
    /// 回包到达时只补刷 quoteAwaitingId == 该 quoteId 的可见卡，已落卡/已失败的卡不重配；
    /// 复用与下一次 configureQuoteFeed 入口处清零，防等待标记串位到新篇。
    var quoteAwaitingId: String?
    var emoteRowHeightConstraint: NSLayoutConstraint?
    /// 109：个人页首卡顶留白标志（仅 .profile 模式、表格第 0 行由容器在
    /// configure 前置 true）。tab 跟移 transform 最大下移 16pt（见
    /// BearyProfileViewController.applyProfileBelowShift：墙→标签布局间隙 16
    /// 即封顶值），而首卡内容顶原为 cell 顶 +14——
    /// tab 视觉底边 = header 底 −2 +16 = 首卡顶 +14，恰好贴住内容顶；
    /// 第二张卡以下不受影响（tab 只压首卡区）。
    /// 首卡时右列顶 14→30：tab 底边到内容顶留 16pt。不改 tab 跟移行为本身，只给首卡加留白。
    /// 110 修正（109 #277 的漏项）：首卡留白只动了右列，头像顶
    /// 约束仍是 build 里写死的 +14——相对右列（30）头像高出 16pt，
    /// 看起来像头像“上移了”。实测头像锚点并未被连带
    /// 抬高（恒为 contentView.top +14，不锚右列），错的是留白没跟
    /// 上头像；修法以头像归位为准：首卡头像顶同右列取 30（与作者行顶
    /// 对齐）；非首卡与首页/时间线一字不动。
    var profileFirstRow = false
    /// 个人页“更多日记”行上方：本卡为日记 tab 最后一篇且后接“更多日记”行时，
    /// 卡片底线整段塌掉（高 0.5 → 0 并隐藏，不留空占位）。#360 删的是“更多日记”
    /// 行自带的顶线，本卡底线是另一条（同为 0.5pt、BearyColors.line、全宽、
    /// 贴 cell 底），故 #360 后截图里仍可见一条粗线。仅个人页容器在
    /// configure 前置 true；其余行、首页模式一律不动；复用时复位。
    var suppressBottomSeparator = false
    var separatorHeightConstraint: NSLayoutConstraint?
    var headerStackTopConstraint: NSLayoutConstraint?
    var avatarTopConstraint: NSLayoutConstraint?
    /// 作者行顶对齐约束：titleStack.top == avatarContainer.top（用户名顶部与头像顶部平行）。
    /// 只在 pinRow 与 recipientRow 都藏时激活（见 updateDiaryStackSpacing）；
    /// 有行在作者行之上时停用、改走头行顶约束。
    var authorRowTopConstraint: NSLayoutConstraint?
    /// 展示审计 G4-10：标题顶对齐约束：entryTitleLabel.top == avatarContainer.top
    /// （标题移到作者行上方后，头像顶改钉最上方文本行——标题在头行栈内且可见时
    /// 钉标题顶，否则钉作者行顶；见 updateDiaryStackSpacing）。
    var titleTopConstraint: NSLayoutConstraint?
    /// 标题行零高约束：标题藏时用 required 把它压到 0 高（#1443 同款：隐藏行
    /// 仍占约 12pt 高会把作者行往下顶，顶掉外部钉顶约束）。
    var titleZeroHeightConstraint: NSLayoutConstraint?
    /// 置顶行／@ 行零高约束：对应行藏时用 required 把它压到 0 高（只在对应行藏时激活，见 updateDiaryStackSpacing）。
    /// 132 真机实测（详情同款）：隐藏行仍占约 12pt 高，栈内链把作者行往下顶，#1443 的
    /// 钉顶约束被栈内部约束顶掉；零高约束钉死它。
    var pinRowZeroHeightConstraint: NSLayoutConstraint?
    var recipientRowZeroHeightConstraint: NSLayoutConstraint?
    /// 头行右缩进恒 −16；⋯ 留位走标题行末 titleMoreSpacer，不再按本人／他人改右缩进。
    var headerStackTrailingConstraint: NSLayoutConstraint?
    /// 头行左缩进（2026-12-10 昵称行清理）：profile 钉头像右缘 +12；
    /// feed 无头像昵称行，钉内容左缘 16（正文栈随头行左缘同移）。两条二选一激活。
    var headerStackLeadingAvatarConstraint: NSLayoutConstraint?
    var headerStackLeadingNoAvatarConstraint: NSLayoutConstraint?
    /// 正文栈顶：头行底 + 6（紧贴用户名下方，取规范标题→正文档 6）；
    /// 头像底约束保留但停用（见 updateDiaryStackSpacing：#1184 后正文栈左缘在名字列、
    /// 头像列下方无文字，头像底不再是下限）；两条 required ≥ 约束定下限，
    /// 一条 999 的 = 约束把栈顶拉回头行底 + 6。
    var bodyStackTopFromAvatarConstraint: NSLayoutConstraint?
    var bodyStackTopFromHeaderConstraint: NSLayoutConstraint?
    var bodyStackTopPinConstraint: NSLayoutConstraint?
    /// L21（91 包，个人主页模式）：本卡正文是否实测超 6 行（折叠按钮是否适用；
    /// 展示审计 G4-07：只按行数判定，300 字门槛已去掉），
    /// configure 时记下，供 setFoldDisplay 就地切换显示用，不再每次重算。
    var foldApplies = false
    /// 就地同步用已显示态（个人主页模式；configure 写入、syncInteraction 维护）：
    /// 回应行显示签名，供判等用，不另建模型副本。
    /// 个人页控制器读行内最新先行回应态（快连点下控制器收到的 entry 形参是
    /// configure 时的旧快照，方向须按本值算）。
    var profileEmoteState: [EmoteCount] { currentEntry?.emotes ?? [] }
    var cellEmoteSignature = ""
    /// 回应行签名守卫有效标记：仅 renderEmotes 完成一次拆建后才置真，
    /// prepareForReuse 时清掉。没有它时，复用后首次渲染空列表会因
    /// 签名同为空串而误判“无变化”跳过拆建、旧篇 chip 残留。
    var cellEmoteSignatureValid = false
    /// 个人主页模式互动禁用态（控制器传入；回应快连点改代次后不再按在途禁用）。
    var profileDisabled = false
    var authorTapInstalled = false

    // MARK: 左列头像（F4：无图时背后首字母圆透出；合并后两页同款容器 + 重试钮）

    let avatarContainer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = BearyColors.line
        v.layer.cornerRadius = 20 // beary-lint: allow（头像 40 半高圆，非卡片圆角档）
        v.clipsToBounds = true
        return v
    }()

    let avatarInitialLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.avatarInitialSmallFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.textAlignment = .center
        return lb
    }()

    let avatarImageView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.contentMode = .scaleAspectFill
        v.clipsToBounds = true
        v.layer.cornerRadius = 20 // beary-lint: allow（头像 40 半高圆，非卡片圆角档）
        v.backgroundColor = BearyColors.alpha(BearyColors.line, 0)
        return v
    }()

    /// 黄脸动态层（Li 2026-12-18）：本人已选黄脸时盖静态图播。
    let animatedAvatarView: BearyWinkfoldAnimatedAvatarView = {
        let v = BearyWinkfoldAnimatedAvatarView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isHidden = true
        return v
    }()

    /// 头像失败重试钮（清单第 13 项）：放 avatarContainer 内（avatarImageView 的兄弟层，
    /// 不拦截作者点按手势；隐藏时不占交互），失败时亮、点按重载头像。
    lazy var avatarRetryButton: BearyFeedRetryButton = {
        return bearyFeedRetryButton(target: self, action: #selector(feedRetryTapped(_:)))
    }()

    // MARK: 头行

    // 112 视觉扫查：@ 行图标用 icon_at（编辑器/草稿箱/消息页 @ 同款），不用 icon_mail 信封。
    let recipientIconView: UIImageView = BearyIconImageView.make(
        image: BearyFeedIconCache.image(named: "icon_at", pointSize: 13),
        tintColor: BearyColors.timelineIconGray)

    let recipientLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 1
        return lb
    }()

    lazy var recipientRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [recipientIconView, recipientLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = self.cardMode == .feed ? 5 : 4
        st.alignment = .center
        return st
    }()

    /// 批 E 卡片位置行：官方 icon_location 13 灰 + 位置文案；公开篇作者本人
    /// 也只看区级（与他人视角一致），不再另附提示行。无位置、或他人视角
    /// 下无区级、或公开篇无区级时整组隐藏，不留空行。
    let locationIconView: UIImageView = {
        return BearyIconImageView.make(
            image: BearyLocationIcon.image(pointSize: 13),
            tintColor: BearyColors.timelineIconGray)
    }()

    let locationLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.lineBreakMode = .byTruncatingTail
        return lb
    }()

    /// 地址与天气之间的间隔（宽 4，与栈间距 4 合计 12pt；无地址时与地址组
    /// 同藏，天气顶到左边缘；固定宽，不被栈拉伸）。
    let locationWeatherSpacer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isHidden = true
        return v
    }()

    /// 行尾吸余 spacer：满宽行富余宽度全由它吸掉（横向抱紧／抗压均为 1），
    /// 天气组贴在地址右侧、不被顶到右边缘；无地址时它仍在行尾，天气顶左。
    /// 不接手势，不挡卡片点按。
    let locationTrailingSpacer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isUserInteractionEnabled = false
        v.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        v.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        return v
    }()

    /// 底行（左下角、正文区下面）：地址在左、天气组在地址右侧；无地址时
    /// 地址组与间隔同藏，天气组顶到左边缘；地址与天气全无时整行由
    /// updateBottomRowVisibility 藏起、不占位。行尾 locationTrailingSpacer
    /// 吸掉富余宽度，天气组贴地址、不顶右缘。
    lazy var locationLineRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [locationIconView, locationLabel, locationWeatherSpacer, weatherGroup, locationTrailingSpacer])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        return st
    }()

    lazy var locationStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [locationLineRow])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.spacing = BearySpace.xs
        st.isHidden = true
        return st
    }()

    /// 标签完整版（2026-11-18）：标签 chips 横向滚动行（位置行之后、回应行
    /// 之前）。横向滚动不换行：标签多时向右滑看全，不撑高卡片；行高固定 28，
    /// chip 高 28、圆角 14，点按走 onTagTapped。无标签时整行隐藏、不占位。
    lazy var tagsStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.sm
        st.alignment = .center
        return st
    }()

    /// 标签行可视高度约束（28pt）：只在有标签时启用；无标签时停用，
    /// 让 bodyStack 把隐藏的整行压为 0。定高不能常驻——隐藏的
    /// arrangedSubview 若仍带高度约束会被栈重新撑开。
    lazy var tagsScrollViewHeightConstraint: NSLayoutConstraint = {
        tagsScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
    }()

    lazy var tagsScrollView: BearyTimelineTagsScrollView = {
        let sv = BearyTimelineTagsScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        sv.isHidden = true
        sv.addSubview(tagsStack)
        NSLayoutConstraint.activate([
            tagsStack.topAnchor.constraint(equalTo: sv.contentLayoutGuide.topAnchor),
            tagsStack.bottomAnchor.constraint(equalTo: sv.contentLayoutGuide.bottomAnchor),
            tagsStack.leadingAnchor.constraint(equalTo: sv.contentLayoutGuide.leadingAnchor),
            tagsStack.trailingAnchor.constraint(equalTo: sv.contentLayoutGuide.trailingAnchor),
            tagsStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            sv.heightAnchor.constraint(equalTo: tagsStack.heightAnchor).withPriority(.defaultHigh),
        ])
        return sv
    }()

    let nameLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        // 展示审计 G4-05：作者名 15 semibold（见 authorNameFont），与标题 18 bold 拉开层级。
        lb.font = BearyDynamicType.authorNameFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 1
        return lb
    }()

    let timeLabel: BearyActivateLabel = {
        let lb = BearyActivateLabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        return lb
    }()

    let weatherImageView: UIImageView = {
        return BearyIconImageView.make(
            tintColor: BearyColors.timelineIconGray, isHidden: true)
    }()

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

    /// 卡片作者行气温（跟天气图标走同一处：有后端 temperature_c 才显，无值不留空位）。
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

    /// 卡片中文天气名（BearyText.weatherNames：晴／多云／阴……；无 key 或查不到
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

    /// 天气组（图标 15 + 中文名 + 气温，间距 6，与旧天气行同款；并进地址行后
    /// 仍是独立一组，三个子视图各自显隐、全藏时整组不占位）。
    lazy var weatherGroup: UIStackView = {
        let st = UIStackView(arrangedSubviews: [weatherWrapLabel, weatherNameLabel, weatherTempLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.tightGap
        st.alignment = .center
        return st
    }()

    /// E3：落点行天气 Lottie 覆盖层（仅 gotoEntry 落点行创建；其他行恒为 nil，
    /// 天气标只显示底层 wx 静态图）。停播时摘层即回到静态图，不改静态图本身。
    var weatherEmoteView: BearyEmoteView?

    lazy var titleStack: UIStackView = {
        // 2026-11-25 Li 定：时间贴昵称右侧（垫片挪到时间组之后吸掉剩余
        // 宽度），不再钉右缘；间距仍统一 6。
        let st = UIStackView(arrangedSubviews: [nameLabel, timeLabel, titleSpacerLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        // 整行统一间距 6。
        st.spacing = BearySpace.tightGap
        // 标题行对齐（Li 2026-10-27 定：两页统一按文字基线对齐）：feed 与
        // profile 均为 .firstBaseline（网页口径 display:flex;align-items:baseline，
        // 16.5 名与 14 时间、天气、心情按基线对齐）。
        st.alignment = .firstBaseline
        st.distribution = .fill
        return st
    }()

    /// 标题行弹性垫片：横向 hugging/compression 均为最低（1），独吞标题行全部
    /// 剩余宽度，使名字／时间／心情组紧贴在左、⋯ 槽位仍在右缘；空间不足时垫片先缩到 0，
    /// 再由名字（defaultLow）截断。空 UILabel 自带基线，不破坏 firstBaseline 对齐。
    let titleSpacerLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        return lb
    }()

    /// R4 App：日记标题行（非作者行 titleStack）。18pt 粗体，走
    /// BearyDynamicType.cardTitleFont()（scaledFont）+ adjustsFontForContentSizeCategory；
    /// 两行截断（小屏及大字号下单行易截断，放宽至 2 行；仍截尾，不另发明文案）；空标题时
    /// isHidden，stack 不为其留高度、不留空行（见 updateEntryTitle）。
    let entryTitleLabel: BearyActivateLabel = {
        let lb = BearyActivateLabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.cardTitleFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 2
        lb.lineBreakMode = .byTruncatingTail
        lb.isHidden = true
        return lb
    }()

    /// 上锁标识（2026-12-11 日记上锁）：标题行时间字右侧的小锁，包内现成
    /// icon_lock，13pt 灰；build() 里插进 titleStack（时间字之后、垫片之前），
    /// configure 按锁态显隐。
    let lockIconView: UIImageView = {
        let v = BearyIconImageView.make(
            image: BearyFeedIconCache.image(named: "icon_lock", pointSize: 13),
            isHidden: true)
        v.accessibilityLabel = NSLocalizedString("diary.locked.accessibility_label", comment: "")
        return v
    }()

    /// 上锁遮罩（2026-12-11 日记上锁）：盖住标题／正文区，重模糊＋底色纱；
    /// build() 里挂 contentView、configure 按锁态显隐，layoutSubviews 里把
    /// ••• 提到最前（遮罩不拦截菜单点按）。
    let lockBlurView = BearyDiaryLockBlurView()

    let contentLabel: BearyActivateLabel = {
        let lb = BearyActivateLabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.diaryBodyFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 0
        // P3-3：长串断行——超长无空格 token 按字符断行，不溢出；字号行高不动。
        lb.lineBreakMode = .byCharWrapping
        // 2026-12-05 三套审查 L-02：标点避头尾——“。”等标点不再单独占一行成孤字。
        lb.lineBreakStrategy = .pushOut
        return lb
    }()

    lazy var foldButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.setTitleColor(BearyColors.gray, for: .normal)
        btn.tintColor = BearyColors.gray
        btn.setImage(BearyFeedIconCache.image(named: "icon_chevron_down", pointSize: 14), for: .normal)
        btn.titleEdgeInsets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        btn.contentHorizontalAlignment = .left
        // 首页口径带内边距（4/2/4/2），个人主页口径无内边距，各保各的。
        if self.cardMode == .feed {
            btn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 2, bottom: 4, right: 2)
        }
        btn.isHidden = true
        btn.addTarget(self, action: #selector(foldButtonTapped), for: .touchUpInside)
        return btn
    }()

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

    let quoteView = BearyQuoteCardView()

    /// 视频日记播放区（第一媒体位，图片条之前）：封面＋播放钮＋时长角标，
    /// 点按用系统播放器播签名 URL；无 video_key/video_url 时隐藏（见 renderVideo）。
    let videoPlayerView = BearyVideoPlayerView()

    /// 录音日记播放区（视频之后、图片条之前，与详情同序）；此前卡片
    /// 没接录音条，带录音日记在卡片整区不显示。
    let voicePlayerView = BearyVoicePlayerView()

    let imagesScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        sv.delaysContentTouches = false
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

    // MARK: 回应行（网页 .emote-row 口径：chip + 行末 + 钮，自动换行；两页统一流式）

    let emoteFlowView: BearyEmoteFlowView = {
        let v = BearyEmoteFlowView()
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    /// 首页模式 + 钮：虚线 34 圆圈（原 BearyFeedDashedAddButton，父类已换 Hit44）。
    var feedAddButton: BearyDiaryCardDashedAddButton?
    /// 个人主页模式 + 钮：与首页同款虚线 34 圆圈（原实心 32 圆钮已随本修统一删除）。
    var profileAddButton: BearyDiaryCardDashedAddButton?

    /// 2026-10-31 卡片 ⋯ 菜单钮（时间线风格）：官方 icon_more 横向三点 21pt 灰色、
    /// 28×28 帧（BearyHit44Button 扩后热区仍 44），挂 contentView 右上角、对齐标题行；
    /// 本人卡显（编辑／删除），其余藏。
    /// 标题行末的 titleMoreSpacer（28 宽 + 8 间距）给 ⋯ 留位，头行右缩进恒 −16。
    lazy var moreButton: UIButton = {
        let btn = BearyHit44Button(type: .custom)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setImage(BearyFeedIconCache.image(named: "icon_more", pointSize: 24), for: .normal)
        btn.tintColor = BearyColors.gray
        btn.widthAnchor.constraint(equalToConstant: 28).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        btn.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        btn.bearyAddPressFeedback()
        btn.accessibilityLabel = NSLocalizedString("detail.more_actions", comment: "")
        btn.isHidden = true
        return btn
    }()

    /// 标题行末 ⋯ 留位垫片：宽 28，与 ⋯（28 框、右沿 −16）之间隔标题行间距 8，
    /// 标题内容末缘恒为 −52；⋯ 藏时垫片同步藏，标题行恢复满宽。
    let titleMoreSpacer: UILabel = {
        // 空 UILabel 自带基线，不破坏标题行 firstBaseline 对齐（titleSpacerLabel 同款口径）。
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.widthAnchor.constraint(equalToConstant: 28).isActive = true
        return lb
    }()

    /// 展示审计 G1-07：卡内游客提示整行已删（原「登录后可回应、收藏 ›」
    /// 44 高一行，游客展开态替掉回应行）。游客点按操作时各操作
    /// 本身走 onRequireLogin 弹登录门，提示行重复，故整删；回应行
    /// 在游客态下也正常显示（点按即弹登录门）。
    /// 注意：该行实为个人主页展开游客态才出，Feed 的 configure 从不碰它——
    /// 审计写的“首页广场卡片”位置有误，改法不变。

    /// 头行栈（2026-11-05 日记布局统一：头像 + 昵称行独占一行，标题/正文不再侵入）：
    /// 只放置顶行、写给行、作者行；左缘贴头像右缘（间距 12），右缩进 16。
    lazy var headerStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [pinRow, recipientRow, entryTitleLabel, titleStack])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.alignment = .fill
        st.distribution = .fill
        // 两栈共用 spacing 0 + 一张对照表（见 updateDiaryStackSpacing）。
        st.spacing = 0
        return st
    }()

    /// 正文栈（2026-11-05 日记布局统一）：折叠正文、图片条、引用卡、位置行、
    /// 回应行一律全宽——左缘与内容左缘齐平（16），不再缩进
    /// 到昵称位置；顶缘取头像底与头行底较大者 + 间距（见 setupConstraints）。
    /// 标题已移到头行栈作者行上方（展示审计 G4-10），不在此栈。
    lazy var bodyStack: BearyPassThroughStackView = {
        quoteView.translatesAutoresizingMaskIntoConstraints = false
        let st = BearyPassThroughStackView(arrangedSubviews: [contentLabel, foldButton, videoPlayerView, voicePlayerView, imagesScrollView, carouselDotsView, inlineGridView, quoteView, locationStack, tagsScrollView, emoteFlowView])
        // 清单 18：中间栈透传回应行扩后热区（只认 emoteFlowView 内钮，其他行不动）。
        st.passThroughRoot = emoteFlowView
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.alignment = .fill
        st.distribution = .fill
        // fixall-cell 2-2：两模式共用 spacing 0 + 一张对照表（见 updateDiaryStackSpacing），
        // 不再靠个人页的基底 spacing 10 补 quote/images/action 三处空缺。
        st.spacing = 0
        return st
    }()

    let separatorView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = BearyColors.divider
        return v
    }()


    /// 置顶标识行（卡片最上方，仅个人页显示）：官方 icon_pin 15（模板图＋deepOrangeText tint，
    /// 2026-12-05 三套审查 L5：橙 tint 白底仅 2.20:1；BearyFeedIconCache 同款缓存口径）＋ 12 semibold 文案；文案色走 deepOrangeText
    /// （文字前景 token，浅色为深橙 #C2410C、深色为预览橙 #ff9500）；非置顶整组隐藏，不留空行。
    /// 2026-11-03 Li 再纠正：置顶标识仅限个人页，广场不画（pinRow 按 cardMode 隐藏）。
    let pinIconView: UIImageView = BearyIconImageView.make(
        image: BearyFeedIconCache.image(named: "icon_pin", pointSize: 15),
        tintColor: BearyColors.deepOrangeText)

    let pinLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = BearyDynamicType.captionSemiboldFont()
        l.adjustsFontForContentSizeCategory = true
        l.textColor = BearyColors.deepOrangeText
        l.text = NSLocalizedString("diary.pin", comment: "")
        return l
    }()

    lazy var pinRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [pinIconView, pinLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        st.isHidden = true
        return st
    }()

    var imageHeightConstraint: NSLayoutConstraint?
    var separatorTopGap: CGFloat {
        // 底线距正文栈 17（线高 1：16 + 1，正文栈底到 cell 底总距仍 18，行高与篇间节奏不变）。
        return 17
    }

    /// 94 包：图片槽位复用——9 只槽位在 init 时一次建好挂进 imagesStack
    /// （条目图片上限 9 张），configure 只改图/宽/显隐，prepareForReuse
    /// 只取消在途加载并隐藏，不再每次销毁重建 UIImageView。合并后首页也走
    /// 槽位（原首页每 configure 新建一批视图）；每槽位带 Feed 口径重试钮
    /// （个人主页原槽位无重试，合并后补齐，池化保留）。
    var imageSlots: [UIImageView] = []
    var imageSlotWidthConstraints: [NSLayoutConstraint] = []
    var imageSlotHeightConstraints: [NSLayoutConstraint] = []
    var imageSlotRetryButtons: [BearyFeedRetryButton] = []
    /// 实况覆盖层（与槽位一一对应）与每槽长按手势：平时隐藏、静态帧仍是
    /// 原槽位 UIImageView；实况就绪后覆盖层显现，长按播实况，点按进灯箱
    /// 不动（长按后的抬手点按凭覆盖层的 suppressTapUntil 压住一次）。
    var imageSlotLiveViews: [BearyLivePhotoView] = []
    var imageSlotLivePresses: [UILongPressGestureRecognizer?] = []

    /// 图片条捏合拼图：双指捏合把间距 8 → 0、圆角 12 → 0（图贴在一起且无圆角），张开恢复 8 / 12。
    /// 只动 imagesStack.spacing 与槽位圆角，不动槽宽/高，不缩放单张图；灯箱自带的
    /// 单图捏合缩放不在此改动范围。状态机见共享 BearyImageStripPinch（本文件顶部）。
    let stripPinch = BearyImageStripPinch()

    /// 轮播圆点行（图片排版第三档）：放进 bodyStack、紧贴图片条下方；
    /// 只在轮播档多图时显，隐藏时栈自动塌掉不占位。
    lazy var carouselDotsView = BearyImageCarouselDotsView()

    /// 图片轮播控制器（卡片／详情／时间线同款，状态机见本文件顶部）。
    let imageCarousel = BearyImageCarousel()

    init(style: UITableViewCell.CellStyle, reuseIdentifier: String?, mode: BearyDiaryCardMode) {
        self.cardMode = mode
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.build()
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        // 仅作兜底（两页 VC 一律走带 mode 的创建，不依赖本初始化）；
        // 默认 feed，与原 BearyFeedCell 的默认行为一致。
        self.cardMode = .feed
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 轮播档：条宽变了（旋转／iPad 居中切换）同步槽宽与偏移。
        imageCarousel.syncLayout()
        // 日记上锁泡沫：区域贴合随布局刷新（两模式都走，profile 不被
        // 下方 feed 专属早退挡住）；••• 提到最前不被遮罩盖。
        if !lockBlurView.isHidden {
            updateLockFoamRegions()
            contentView.bringSubviewToFront(moreButton)
        }
        // 回应行高随 flow 实测走（两模式）；折叠判定以实测行宽为准，初次
        // configure 时 cell 宽可能尚未落位（用屏宽估算），布局落位后若溢出
        // 结论变了，在此纠正一次（结论稳定后不再变动，不会往复）。
        let emoteHeightChanged = updateEmoteRowHeight()
        // 个人主页：回应行高在初次布局（宽未落位、走估算）与落位后不一致时，
        // 行高会变一次；此前个人主页没有行高重算回调（首页有 onNeedsRowReload），
        // 行高停留在初算值、内容溢出或回缩即表现为滑动抽搐。异步通知一次，
        // 控制器走 begin/end 平滑重算该行（可见行才刷，见控制器接线）。
        if cardMode == .profile, emoteHeightChanged, !BearyLockRowUpdate.isReconfiguring,
           let entryIdValue = cellEntryId,
           let settledHeight = emoteRowHeightConstraint?.constant {
            let key = (entryId: entryIdValue, height: settledHeight)
            if lastEmoteHeightNotified?.entryId != key.entryId || lastEmoteHeightNotified?.height != key.height {
                lastEmoteHeightNotified = key
                let binding = lockBlurView.bindingGeneration
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.cellEntryId == entryIdValue,
                          self.lockBlurView.bindingGeneration == binding,
                          self.emoteRowHeightConstraint?.constant == settledHeight else { return }
                    self.onNeedsRowReload?()
                }
            }
        }
        guard cardMode == .feed else { return }
        if currentEntry != nil, contentLabel.bounds.width > 0 {
            let overflow = measuredFoldOverflow(contentWidth: contentLabel.bounds.width)
            if overflow != foldOverflow {
                foldOverflow = overflow
                applyFoldVisibility(overflow: overflow)
                updateDiaryStackSpacing()
            }
        }
        // 内联 GIF 覆盖层：label 宽变或文本重建后跟帧刷新（签名未变时内部短路，不重载）。
        refreshGIFOverlays()
        // 日记上锁：遮罩显隐时 ••• 须一直在最前（遮罩挂 contentView，默认会
        // 盖住后加的 moreButton）；未上锁时不做事。
        if !lockBlurView.isHidden {
            contentView.bringSubviewToFront(moreButton)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 离屏即停播（cell 复用池离树时动画不空转）；入窗后刷新（可见才播）。
        // 上锁泡沫盖着时内联 GIF 不播（糊着动也漏轮廓），揭示后恢复。
        let visible = window != nil && !isLockFoamActive
        bodyGIFOverlay.setVisible(visible)
        titleGIFOverlay.setVisible(visible)
        bodyMoodOverlay.setVisible(visible)
        titleMoodOverlay.setVisible(visible)
        if visible { refreshGIFOverlays() }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 首页模式：心情与公开行边框需重刷（chip 边框已由 BearyEmoteChipView
        // 自带 trait 重刷，此处不再调 renderEmotes——两套并存已摘掉一套）。
        // 主题切换时正文内联心情附件需换深浅变体，故两模式
        // 都重建正文（仅换附件变体，折叠态与行数不动）。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle, let e = currentEntry,
           !BearyDiaryLock.isLockedUnrevealed(entry: e) {
            contentLabel.attributedText = attributedBody(e.content ?? "", fontSize: currentBodyFontSize)
        }
        // 审计第 27 项：内容字号档变化时立即重建可见卡片富文本——
        // attributed 字号不随 adjustsFont 自动跟随，旧口径要等下次 configure
        // 才重解，字号切换当下卡片停留在旧字号。纯文本 label 靠 adjustsFont
        // 自动跟随，不在此重设。previous 为 nil 时不是一次变化（首现），不触发。
        // 系统“粗体文本”开关同走本路径：legibilityWeight 变化时富文本里
        // 的字重同样不随 adjustsFont 自动重解（scaledFont 在建字时读
        // isBoldTextEnabled），不重建则开关切换当下卡片停留在旧字重。
        if previousTraitCollection != nil,
           previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
               || previousTraitCollection?.legibilityWeight != traitCollection.legibilityWeight,
           let e = currentEntry {
            updateEntryTitle(e.title)
            if cardMode == .feed {
                updateContentAndFold()
            } else if BearyDiaryLock.isLockedUnrevealed(entry: e) {
                let rows = BearyDiaryLock.bubbleBodyFractions(content: e.content, seed: 1).count
                contentLabel.attributedText = NSAttributedString(
                    string: (e.content ?? "").trimmed.isEmpty
                        ? "" : BearyDiaryLock.blankLines(max(1, rows)),
                    attributes: [.font: BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: currentBodyFontSize))])
                contentLabel.numberOfLines = 0
            } else {
                contentLabel.attributedText = attributedBody(e.content ?? "", fontSize: currentBodyFontSize)
                if foldApplies {
                    setFoldDisplay(expanded: isExpanded, animated: false)
                } else {
                    contentLabel.numberOfLines = 0
                }
            }
            // 行高：只刷本可见行（控制器 begin/end 平滑重算），不 reloadData、
            // 不滚动——阅读位置不动。异步发，避免在 trait 传播中途改表；
            // 复用或又变档时凭 entryId + 档位复核，过期通知丢弃。
            let entryIdValue = cellEntryId
            let categoryValue = traitCollection.preferredContentSizeCategory
            let legibilityValue = traitCollection.legibilityWeight
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.cellEntryId == entryIdValue, self.currentEntry != nil,
                      self.traitCollection.preferredContentSizeCategory == categoryValue,
                      self.traitCollection.legibilityWeight == legibilityValue else { return }
                self.onNeedsRowReload?()
            }
        }
        // 主题/字号档变化后正文/标题已重建，GIF 覆盖层跟帧刷新（签名未变时短路）。
        refreshGIFOverlays()
        guard cardMode == .feed else { return }
        if currentEntry == nil { return }
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refreshMoreRow()
        }
    }

    override func prepareForReuse() {
        BearyBatchOperations.invalidateRowPresentation(self)
        super.prepareForReuse()
        resetImageStripPinch()
        imageCarousel.deactivate(scrollView: imagesScrollView)
        // iCity 举报退场动画只动 contentView（alpha/transform），复用时复位，防残留到下一行。
        contentView.alpha = 1
        contentView.transform = .identity
        // 审计动效组：错峰入场动的是 cell 本体（alpha/transform），复用时须同步
        // 复位本体并清掉在途（含延迟未起播）动画，防残留到下一行。
        layer.removeAllAnimations()
        alpha = 1
        transform = .identity
        // 多选右移在内层（见 BearyBatchShiftable），复用同步复位，
        // 防选中行右移串到下一行。
        for shiftView in batchShiftViews { shiftView.transform = .identity }
        profileFirstRow = false
        suppressBottomSeparator = false
        separatorHeightConstraint?.constant = BearyColors.dividerHeight
        avatarTopConstraint?.constant = 14
        // 可见性图标恒藏（2026-12-06 本地优先收窄：可见性图标已删）。
        // 置顶标识行复位，防上一行置顶串位到下一行。
        pinRow.isHidden = true
        // 日记上锁复位：遮罩藏起、锁图标藏起、VoiceOver 隐藏全清（configure 按新篇重设）。
        lockBlurView.resetForReuse()
        lockIconView.isHidden = true
        entryTitleLabel.accessibilityElementsHidden = false
        bodyStack.accessibilityElementsHidden = false
        // VoiceOver 合并文案与隐藏态复位，防上一行合并串到下一行
        // （configure 的 applyLockAppearance 按新篇重设）。
        entryTitleLabel.accessibilityLabel = nil
        contentLabel.accessibilityLabel = nil
        contentLabel.accessibilityElementsHidden = false
        timeLabel.accessibilityLabel = nil
        for label in [entryTitleLabel, contentLabel, timeLabel] {
            label.accessibilityTraits = []
            label.accessibilityHint = nil
            label.onActivate = nil
        }
        timeLabel.accessibilityElementsHidden = false
        weatherNameLabel.accessibilityElementsHidden = false
        weatherTempLabel.accessibilityElementsHidden = false
        // 批 E：位置行复位，防上一行位置串位到下一行。
        locationStack.isHidden = true
        locationLabel.text = nil
        // 标签完整版（2026-11-18）：标签行复位，防上一行标签串位到下一行。
        tagsScrollView.isHidden = true
        tagsScrollViewHeightConstraint.isActive = false
        for view in tagsStack.arrangedSubviews {
            tagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        onTagTapped = nil
        separatorView.isHidden = false
        // 视频复用时停播并清封面，防串位到下一行。
        videoPlayerView.clear()
        // 录音复用时停播隐藏，防串位到下一行。
        voicePlayerView.clear()
        voicePlayerView.shouldPlay = nil
        onImageTapped = nil
        onQuoteSelected = nil
        responsePicker = nil
        onEmoteChanged = nil
        onEmoteAddRequested = nil
        onRequireLogin = nil
        onMoreRequested = nil
        onAuthorTapped = nil
        onNeedsRowReload = nil
        onNeedsFoldAnimation = nil
        onNeedsEmoteRowAnimation = nil
        onContextMenuEdit = nil
        onContextMenuDelete = nil
        onEmoteTap = nil
        onEmoteAdd = nil
        onQuoteTap = nil
        onFoldToggle = nil
        onTapImages = nil
        inlineGridView.configure(imageKeys: [])
        inlineGridView.isHidden = true
        currentEntry = nil
        cellEntryId = nil
        currentImageKeys = []
        // 内联 GIF 覆盖层复用时清理（动画停播、图层摘掉，防串位到下一行）。
        bodyGIFOverlay.clear()
        titleGIFOverlay.clear()
        bodyMoodOverlay.clear()
        titleMoodOverlay.clear()
        isExpanded = false
        foldOverflow = nil
        foldApplies = false
        cellEmoteSignature = ""
        cellEmoteSignatureValid = false
        profileDisabled = false
        // 80 包 A4：错峰改 cell.alpha/transform，对称复位。
        alpha = 1
        transform = .identity
        // 80 包 B4-1：池 chip 离树时先停其播放器，复用分支按 key 决定重播或重建。
        // 圆角长方形根治：chip-out 会把摘下 chip 缩到 0.5 后留池，复用时若不复位
        // transform，flow 按帧设 frame 会使 bounds 翻倍、固定 16 圆角显示成 8、
        // 内容缩半——截图第三只 chip 即此状；此处与 renderEmotes 复用处双重复位。
        for chip in emoteChipPoolByKey.values {
            chip.stopPlayer()
            chip.transform = .identity
            chip.alpha = 1
        }
        currentEmoteList = []
        chipKeys = []
        emoteSubmitter.reset(baseline: [])
        emoteStagedRemovals.removeAll()
        emoteDeferredFailure = nil
        emotePickLocked = false
        emotePickLockedKey = nil
        quoteTapId = nil
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        quoteAwaitingId = nil
        for sub in emoteFlowView.subviews {
            sub.removeFromSuperview()
        }
        emoteRowHeightConstraint?.constant = 0
        moreButton.isHidden = true
        titleMoreSpacer.isHidden = true
        headerStackTrailingConstraint?.constant = -16
        // 游客态复位：回应行默认显（G1-07 提示条已删，游客点按操作即弹登录门）。
        emoteFlowView.isHidden = false
        avatarImageView.bearySetImage(url: nil, placeholder: nil)
        animatedAvatarView.configure(slug: nil)
        avatarInitialLabel.text = nil
        avatarRetryButton.isHidden = true
        avatarRetryButton.retryURL = nil
        recipientRow.isHidden = true
        recipientLabel.text = nil
        // 94 包：槽位复用——只取消在途加载并隐藏，不摘不销毁；重试钮同步隐藏。
        for (slotIndex, slot) in imageSlots.enumerated() {
            slot.bearySetImage(url: nil)
            slot.isHidden = true
            if slotIndex < imageSlotRetryButtons.count {
                imageSlotRetryButtons[slotIndex].isHidden = true
                imageSlotRetryButtons[slotIndex].retryURL = nil
            }
            // 实况覆盖层同步清掉（在途加载凭 token 丢弃，复用不串位到下一行）。
            if slotIndex < imageSlotLiveViews.count {
                imageSlotLiveViews[slotIndex].clear()
            }
            if slotIndex < imageSlotLivePresses.count, let press = imageSlotLivePresses[slotIndex] {
                slot.removeGestureRecognizer(press)
                imageSlotLivePresses[slotIndex] = nil
            }
        }
        imagesScrollView.isHidden = true
        imageHeightConstraint?.constant = 0
        nameLabel.text = nil
        timeLabel.text = nil
        entryTitleLabel.text = nil
        entryTitleLabel.isHidden = true
        contentLabel.attributedText = nil
        contentLabel.text = nil
        foldButton.isHidden = true
        quoteView.clear()
        quoteView.isHidden = true
        stopWeatherLottie()
        weatherImageView.image = nil
        weatherImageView.isHidden = true
        weatherWrapLabel.isHidden = true
        weatherNameLabel.text = nil
        weatherNameLabel.isHidden = true
        weatherTempLabel.text = nil
        weatherTempLabel.isHidden = true
        locationWeatherSpacer.isHidden = true
    }

    /// 展开态（只读，供控制器判断本次点按是展开还是收起）。
    var isFoldExpanded: Bool { isExpanded }

    /// 卡正文字号 17pt（2026-11-29 Li 定 16pt；2026-12-08 Li 改 17pt；短句 19／长文 16.5 已作废）。
    /// 仅表情放大（2026-11-18 Li 定）叠加其上：1–3 个纯表情时基准字号 ×2，
    /// 显示与量算都走此处，行间距按字号×1.41 口径跟字号走。
    var currentBodyFontSize: CGFloat {
        guard let entry = currentEntry, !isLockFoamActive else { return 17 }
        let base: CGFloat = 17
        return BearyText.isEmojiOnlyBodyText(entry.content ?? "") ? base * BearyText.emojiOnlyFontScale : base
    }

    /// 回应行高落定通知去重（entryId + 高度）：布局中行高初算与落位宽不一致
    /// 时会变一次，通知控制器重算该行；同一 (entry, 高度) 只通知一次，防
    /// reloadRows → 再布局 → 再通知的循环。
    var lastEmoteHeightNotified: (entryId: String, height: CGFloat)?

    /// 回应点按门（2026-12-06 本地优先收窄）：回应只给自己的日记贴，
    /// 卡片上全是自己的日记——有 id 即可贴，不再按公开／仅好友／互关设门。
    var canPostEmoteForCurrentEntry: Bool {
        guard currentEntry != nil, let entryId = cellEntryId, !entryId.isEmpty else { return false }
        return true
    }
}

// UITableViewCell 在新 SDK 下已自带 UIGestureRecognizerDelegate 遵循，
    // 故此处不再重复声明协议、方法改 override；行为与 #429 原意一致。
extension BearyDiaryCardCell {
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只放行本图片条捏合与条自身滚动平移的共存：捏合 began 即禁了条的
        // 滚动，故自家平移本就滑不动；外层列表的竖滑若也放行，两指捏合时
        // 手指稍带竖向漂移就会一边捏合一边滚页。先识别意图者胜：捏合先成立
        // 则外层平移失败，竖滑先成立则捏合失败，不再双轨并行。
        // 该 delegate 只挂在捏合手势上，不影响点赞、点图等其他手势。
        return otherGestureRecognizer is UIPanGestureRecognizer
            && otherGestureRecognizer.view === imagesScrollView
    }

    /// 时间线多图卡片捏合优先于外层列表竖滑：落在图片条上的双指捏合，
    /// 要求外层滚动视图的平移等它先失败——捏合一旦成立，外层平移随之失败；
    /// 单指滑动时捏合无从成立，直接放行，不拖慢列表滚动。只认外层滚动视图
    /// 的平移（UITableView 的竖滑），条自身平移仍走上面的共存口径；详情页
    /// 不走这条，不动。两指同向平移（双指滚页）时捏合始终不成立，外层竖滑
    /// 须等手指抬起、捏合失败后才认，是本修法的已知取舍。
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer.view === imagesScrollView,
              otherGestureRecognizer is UIPanGestureRecognizer,
              let otherScrollView = otherGestureRecognizer.view as? UIScrollView,
              otherScrollView !== imagesScrollView,
              gestureRecognizer.numberOfTouches >= 2,
              imageSlots.filter({ !$0.isHidden }).count >= 2 else { return false }
        return true
    }
}

extension BearyDiaryCardCell: BearyBatchShiftable {
    /// 多选右移落内层：contentView 直属子视图全列（与旧整 cell
    /// 右移同视觉），表格重写 cell.frame 不再抵消。
    var batchShiftViews: [UIView] {
        [avatarContainer, headerStack, bodyStack, lockBlurView, separatorView, moreButton]
    }
}

extension BearyDiaryCardCell: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === imagesScrollView else { return }
        imageCarousel.scrollViewDidScroll(scrollView)
    }
}

// MARK: - 行高估算（estimatedHeightForRowAt 用）
//
// 背景：三处日记列表（首页/个人页/时间线）都用 automaticDimension + 固定
// estimatedRowHeight（220/220/180），纯文字卡约 150pt、有图卡 400pt+，
// 估算与真实差近 200pt，表在滚动中逐行量出真实高度时 contentSize 不断
// 修正，滚动指示条跳变、reload 后滚动位置漂移。
// 本估算只复刻布局里决定高度的量，不碰真实行高计算：正文用与
// measuredFoldOverflow 同款 boundingRect（diaryBodyFont 17 + 行间距口径），
// 其余按约束与 updateDiaryStackSpacing 的对照表逐项累加。引用卡/回应行等
// 可变行取固定近似值，估算允许几十 pt 的误差，目标是把误差从 200pt 级
// 降下来，不是逐像素复刻。
/// 正文估高缓存：estimatedHeightForRowAt 在滚动/reload 时对同一行反复
/// 调用，无缓存时每回全文 boundingRect 排版，是首页滚动固定税。
/// 键含正文哈希＋宽＋行距口径＋字号；正文改了哈希即变，不串篇。
private let bearyEstimatedTextHeightCache: NSCache<NSString, NSNumber> = {
    let cache = NSCache<NSString, NSNumber>()
    cache.countLimit = 1024
    return cache
}()

extension BearyDiaryCardCell {

    private static func cachedEstimatedTextHeight(
        _ text: String, width: CGFloat, spacingKey: String, font: UIFont,
        measure: () -> CGFloat
    ) -> CGFloat {
        var hasher = Hasher()
        hasher.combine(text)
        let key = "\(hasher.finalize())|\(text.utf16.count)|\(Int(width.rounded()))|\(spacingKey)|\(font.fontName)|\(font.pointSize)" as NSString
        if let hit = bearyEstimatedTextHeightCache.object(forKey: key) {
            return CGFloat(truncating: hit)
        }
        let height = measure()
        bearyEstimatedTextHeightCache.setObject(NSNumber(value: Double(height)), forKey: key)
        return height
    }

    /// 正文纯文本高度：与 attributedBody 同款字体 + 行高倍数，只量文字本身，
    /// 不含心情缀尾附件（附件只占末行尾部，可忽略）。
    /// font 为 nil 时按 diaryBodyFont（17）量；时间线行走下面 lineSpacing 口径变体（与正文统一口径同 pitch）。
    static func estimatedTextHeight(_ text: String, width: CGFloat, lineHeightMultiple: CGFloat, font: UIFont? = nil) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let resolvedFont = font ?? BearyDynamicType.diaryBodyFont()
        return cachedEstimatedTextHeight(text, width: width, spacingKey: "m\(lineHeightMultiple)", font: resolvedFont) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = lineHeightMultiple
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: text, attributes: [
            .font: resolvedFont,
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
        }
    }

    /// 正文纯文本高度（lineSpacing 口径）：与上面 lineHeightMultiple 版同款，
    /// 只把行高倍数换成行间距离，供时间线行高估算与 configure 内正文段落同口径
    /// （行距 pitch 与正文统一口径同值，首行顶不垫空白）。
    static func estimatedTextHeight(_ text: String, width: CGFloat, lineSpacing: CGFloat, font: UIFont? = nil) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let resolvedFont = font ?? BearyDynamicType.diaryBodyFont()
        return cachedEstimatedTextHeight(text, width: width, spacingKey: "s\(lineSpacing)", font: resolvedFont) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: text, attributes: [
            .font: resolvedFont,
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
        }
    }

    /// 单行高（与 measuredFoldOverflow 同款 "X" 量法，供折叠 6 行封顶用）。
    static func estimatedSingleLineHeight(lineHeightMultiple: CGFloat, font: UIFont? = nil) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = lineHeightMultiple
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: "X", attributes: [
            .font: font ?? BearyDynamicType.diaryBodyFont(),
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
    }

    /// 单行高（lineSpacing 口径）：与上面 lineHeightMultiple 版同款，
    /// 只把行高倍数换成行间距离，供 estimatedCardHeight 与显示同口径
    /// （单行不含行间距离，行 pitch 与正文统一口径同值，首行顶不垫空白）。
    static func estimatedSingleLineHeight(lineSpacing: CGFloat, font: UIFont? = nil) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: "X", attributes: [
            .font: font ?? BearyDynamicType.diaryBodyFont(),
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
    }

    /// 卡片行高估算（首页/个人页共用）。作者行删整行后两模式同口径：
    /// 无头像昵称行、左 16，列宽 tableWidth − 32；行距与卡片一致
    /// （lineSpacing 口径）。
    static func estimatedCardHeight(for entry: Entry, mode: BearyDiaryCardMode, expanded: Bool, firstRow: Bool, tableWidth: CGFloat) -> CGFloat {
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            return BearyDiaryLock.maskedHeight(for: entry)
        }
        let contentWidth = max(0, tableWidth - 32)
        let text = entry.content ?? ""
        // 正文字号 16pt 与仅表情放大（×2）叠加，
        // 与显示（currentBodyFontSize 同口径）同字号量。
        var bodyFont = BearyDynamicType.diaryBodyFont()
        if BearyText.isEmojiOnlyBodyText(text) { bodyFont = bodyFont.withSize(bodyFont.pointSize * BearyText.emojiOnlyFontScale) }
        // 行距与显示同口径：bodyLineSpacing，行 pitch = 字号×1.41。
        let lineSpacing = BearyDynamicType.bodyLineSpacing(for: bodyFont)
        let fullHeight = estimatedTextHeight(text, width: contentWidth, lineSpacing: lineSpacing, font: bodyFont)
        let singleHeight = estimatedSingleLineHeight(lineSpacing: lineSpacing, font: bodyFont)
        // lineSpacing 口径：单行高不含间距，行数须按 (full + spacing) / (single + spacing) 计；
        // 直接 full/single 会把 (n−1) 份间距算进行数（6 行量成 9 行）。
        // 空正文 fullHeight 为 0 时行数记 0（旧公式同值）。
        let lines = singleHeight > 0 && fullHeight > 0 ? Int(ceil((fullHeight + lineSpacing) / (singleHeight + lineSpacing) - 0.01)) : 0
        // 与 measuredFoldOverflow 同口径：只按行数判定折叠（展示审计 G4-07，
        // 300 字前置门槛已去掉，短文超 6 行也折叠）。
        let overflow = lines > 6
        var textHeight = fullHeight
        if overflow && !expanded { textHeight = CGFloat(6) * singleHeight + CGFloat(5) * lineSpacing }  // 6 行显示高 = 6 × 单行高 + 5 份行间距离（lineSpacing 口径，单行不含间距）

        let imageKeys = (entry.images ?? []).filter { !$0.isEmpty && !BearyGIF.isInlineImageKey($0, content: text, title: entry.title ?? "") }
        let hasImages = !imageKeys.isEmpty
        let hasTitle = !(entry.title ?? "").trimmed.isEmpty
        let hasQuote = entry.quote != nil || entry.quoteId != nil
        let hasLocation = !(entry.locationName ?? "").isEmpty || !(entry.locationDistrict ?? "").isEmpty
        let hasTags = !(entry.tags?.normalizedTags ?? []).isEmpty

        var height: CGFloat = (mode == .profile && firstRow) ? 30 : 16  // 顶距（个人页首卡 30）
        if mode == .profile && entry.isPinned { height += BearyDynamicType.captionSemiboldFont().lineHeight + 10 } // 置顶行行高 + 间距 10
        // 作者行删整行：两模式头行只剩时间行（secondaryFont 单行）。
        height += BearyDynamicType.secondaryFont().lineHeight
        if (entry.mentionedName ?? "").isEmpty == false { height += 21 } // @ 行 17 + 间距 4
        height += 12   // 头行→正文（2026-12-10 Li 定，时间线同款）
        if hasTitle { height += 20 + 6 }                                 // 标题行 + 间距
        height += textHeight
        if overflow { height += 6 + 20 + 14 } else { height += 14 }      // 折叠钮行 / 正文→下行
        if hasImages {
            if BearyImageLayout.current == .grid && imageKeys.count > 1 {
                // 九宫格档：网格高（与内联视图同一公式，宽取正文列宽 contentWidth）+ 间距；单图仍走图片条。
                height += BearyInlineImageGridView.height(forWidth: contentWidth, count: imageKeys.count) + 12
            } else if BearyImageLayout.current == .carousel && imageKeys.count > 1 {
                // 轮播档：统一容器高（列宽 3:4 夹 [216,340]）＋条→圆点 8
                // ＋圆点行 16＋圆点→下行 12。
                height += BearyImageStrip.carouselHeight(pageWidth: contentWidth) + BearyImageCarousel.dotsTopSpacing + BearyImageCarouselDotsView.rowHeight + BearySpace.md
            } else if BearyImageLayout.current != .row && imageKeys.count == 1 {
                // 单图跟版式：完整显示统一高＋间距，无圆点行。
                height += BearyImageStrip.carouselHeight(pageWidth: contentWidth) + 12
            } else {
                height += BearyImageStrip.height + 12                              // 图片条 + 间距
            }
        }
        if hasQuote { height += 72 + 12 }                                // 引用卡（近似）+ 间距
        if hasLocation { height += 18 + 14 }                             // 位置行 + 间距
        if hasTags { height += 28 + 14 }                                 // 标签行 28 + 标签行→回应行间距 14
        height += 34 + 10   // 小熊回应行（单贴 +／chip 34）+ 行上间距估算
        height += 18   // 底线 17 + 1
        return height
    }
}
