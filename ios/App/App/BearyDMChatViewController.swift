import UIKit
import AVFoundation
import Network

// MARK: - 私信：会话页（聊天页，modal 全屏）
//
// 四档开放：文字＋图片（输入条左侧加号选图，人人可用，不走 Plus 门）；
// 左滑回复、无群聊、无撤回/编辑。
// 档位由对方设置决定；无权限时页顶横幅提示并禁用输入（见 dmNotAllowed）。
// 标已读只在用户实际看到最新消息时：进页首拉到底、回到底部、点按“新消息”
// pill 跳到底、或手动滚到底后才调 dm/read；读旧消息时回包带了新到的对方
// 消息只出 pill、不标已读，未读一直留到用户真正看到那条消息。
// 对方发来新消息时沿用现有列表刷新口径（下拉刷新 + 重进），不另搭长连接、不搭推送。
// 已读回执（2026-11-29 Li 定，v3 预览；2026-11-30 Li 定：每条本人行都画，
// 覆盖「只画最后一条」）：本人行外左侧画状态标——时钟=发送中／未确认，
// 单勾=已送达，双勾=对方已读，失败画 alert 点按重发；状态标底边与时间行
// 底边对齐（非组尾行无时间行，贴气泡底）；对方行不画。已读靠 60 秒轮询
// 刷新，不新加实时通道。时间行不再写「· 未确认」（时钟图标即表达该状态）。
// 档位不允许时 history/send 回 403 dm_not_allowed：页顶横幅提示并禁用输入；
// 拉黑 403 仍走原“会话已关闭”路径，不泄露拉黑方向。
// 乐观发送（2026-11-04 Li 定，取代旧“服务端确认后重拉再落行”口径）：
// 点发送即把消息落到记录末尾（0.22s 淡入 + 从输入条位置轻微上浮），输入框
// 立即清空；成功后靠重拉与服务端行配对认领、替换成本行；网络失败时本行
// 侧边出 alert 图标（44pt 热区），点按重发。超时/结果未知不认失败——
// 无法确认是否已送达，谎称失败或谎称成功都会错，改走撤行 + 草稿回填 + toast。

/// 翻旧加载态浮标的命中容器：视觉保持 32pt 胶囊不变；失败态点按重试时
/// point(inside:) 把命中纵向扩到 44pt（规范 §5：失败重试 ≥44），加载态
/// 不扩，避免多占列表的触摸区。扩区只扩命中、不改视觉，不遮挡下面的消息。
/// 读屏入口：普通 UIView 不响应 VoiceOver 双击，故以 button 语义暴露，
/// 激活转发现有点按同一方法 olderLoadingViewTapped()（→ loadOlder()），
/// 不另写业务逻辑（见 setOlderLoadingState，仅失败态设为无障碍元素）。
private final class OlderLoadingHitView: UIView {
    /// 仅失败态扩热区；加载中／平时保持视觉帧命中。
    var expandsHitArea = false
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard expandsHitArea else { return super.point(inside: point, with: event) }
        let dx: CGFloat = bounds.width < 44 ? (44 - bounds.width) / 2 : 0
        let dy: CGFloat = bounds.height < 44 ? (44 - bounds.height) / 2 : 0
        if dx == 0 && dy == 0 { return super.point(inside: point, with: event) }
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

final class BearyDMChatViewController: UIViewController, UITableViewDelegate, UITableViewDataSource, UITextViewDelegate, UITextFieldDelegate {

    /// 对方（id 必填；容器只在 id 存在时建页）。
    let peer: BearyAPI.FriendUser
    /// 未登录时调用：容器接线到登录门。
    var onRequireLogin: (() -> Void)?
    /// 顶栏关闭点按：容器接线到 dismiss。
    var onBack: (() -> Void)?
    /// 页关闭后调用：容器接线刷新会话列表与通知未读（会话页不直接碰别页模型）。
    var onClosed: (() -> Void)?

    private let tableView = UITableView(frame: .zero, style: .plain)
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
    private let emptyLabel = UILabel()
    // 空态走 BearyStateView（仅无消息时显，与 emptyLabel/loadFailedStateView 同槽位居中、互斥；
    // 会话已关闭分支仍用 emptyLabel）。
    private let emptyStateView = BearyStateView()
    /// 审计第 26 项第 1 项：会话失效遮罩——当前无账号（退出/过期/他设备登出）
    /// 时盖住已加载的私信内容，不关页、不清表；同号重新验证成功后撤掉。
    /// 纯不透明底色、无文案，不复用空态/加载态（两者都带文案且各有互斥逻辑）；
    /// 只盖顶栏以下的内容区，顶栏返回钮仍可点，permBanner（无消息内容）不盖。
    private let sessionMaskView = UIView()
    // 首载骨架行（第 9 题）：首次加载态改气泡骨架行（见 BearyDMChatSkeletonCell），
    // 不再复用 BearyStateView 转圈＋“加载中…”；只在“首次请求且尚无本地/旧消息”
    // 时出现；有旧消息时保留内容后台刷新。骨架行数与会话列表／广场同款 3 行。
    private let skeletonRowCount = 3
    private var firstLoadPending = true

    /// 首载骨架行是否在屏——首次请求未落定、尚无消息、且不在下拉刷新中
    /// （下拉刷新自带转圈，不叠加骨架）。本地回填出内容后 messages 非空，骨架即退。
    private var showingSkeleton: Bool {
        firstLoadPending && messages.isEmpty
            && tableView.refreshControl?.isRefreshing != true
    }
    /// 缓存优先第 8 条：本地读盘是否已回包。BearyDMStore.messages 走
    /// ioQueue.async＋回主线程，必定晚于 viewDidLoad 末尾同步调的
    /// loadLatest()；首屏加载态须等它回包后再断言，否则本地有消息
    /// 也会先闪一下“加载中…”再被盖住。
    private var localMessagesLoaded = false
    /// 新一轮 01：相对时间分钟边界刷新定时器（页面统一持有，不进 Cell）。
    private var relativeTimeTimer: Timer?
    /// 60 秒轮询（通知页 pollTimer 同款口径）：聊天页打开时对方发来的新消息
    /// 实时出现，不用退出重进。每拍走 loadLatest()——在途守卫、锚点保位、
    /// 新消息 pill 全走原有路径；标已读只在已到底部时（见 markReadIfNeeded），
    /// 读旧消息时回包不标；无变化时只换同内容，不闪不丢位。
    /// 第二批体验检查第 9 项：连续失败指数退避——loadLatest 连续失败时
    /// 下一拍拉长（60 秒→120 秒→300 秒封顶），成功一次即复位回 60 秒；
    /// 弱网（NWPathMonitor 报不满足）时停轮询，恢复后立即重拉一次。
    private var pollTimer: Timer?
    /// loadLatest 连续失败次数（成功即清零；只影响轮询间隔，不拦手动刷新）。
    private var pollFailureCount = 0
    /// 弱网监听（图片预热器同款：每页自持一个轻量 monitor，只读 path.status）。
    private var networkMonitor: NWPathMonitor?
    /// 首报前默认有网，不拦首拉；断网后由回调置 false 并停轮询。
    private var isNetworkSatisfied = true
    // 新行首次出现透明度过渡的已播记账（按消息 id 键，已有行更新不重播）。
    private var fadedRowKeys = Set<String>()
    private let inputBar = UIView()
    /// 输入框盒子（预览 v11 的胶囊输入框）：玻璃底＋半圆胶囊，
    /// 内装引用卡片（上）与输入框（下）；发送钮在盒子外。
    private let inputBoxView = UIView()
    /// 胶囊描边 overlay：只画 1pt line 边框，盖在盒子玻璃之上（见 setup 处注释）。
    private let inputBoxBorderView = UIView()
    private let inputTextView = UITextView()
    // 审计：发送钮视觉高 32 不变，热区用 Hit44 扩到 44（读“全部已读”钮同款口径）。
    private let sendButton = BearyHit44Button(type: .system)
    /// 私信发图（2026-11-29 Li 定，人人可用，不走 Plus 门）：输入条左侧
    /// 加号（官方 icon_plus），点按选一张图；先乐观落行（本地图即显），
    /// 后台按日记图片约束上传（HEIC/JPEG、5MB 以内，超了压成 1600px JPEG），
    /// 拿到 key 再调 dm/send 带 image_key。加号布局常数见底部静态值。
    private let plusButton = BearyHit44Button(type: .system)
    /// 加号显隐门控（未回 3 条限制，2026-11-29 Li 定方案 2）：互关始终
    /// 显示；非互关时对方没回之前不显示，对方一回就实时恢复（带出现动效）。
    /// 现行基底里未回限制是零命中，由本支自带实现（见 updatePlusButtonVisibility）。
    private var isMutual: Bool? = nil
    /// 加号当前是否显示（约束换挡与多行窄宽的口径，见 updatePlusButtonVisibility）。
    private var plusButtonShown = true
    private var inputBoxLeadingWithPlusConstraint: NSLayoutConstraint?
    private var inputBoxLeadingNoPlusConstraint: NSLayoutConstraint?
    /// 待发图片行的本地图（localKey → UIImage）：只活在内存里——服务端行
    /// 认领后即丢；重启恢复的待发凭已上传的 key 走直链加载。
    private var pendingLocalImages: [String: UIImage] = [:]
    /// 图片上传在途（localKey 集）：同图上传中不再重复起传。
    private var imageUploadingKeys = Set<String>()
    /// 私信语音（2026-12-02 Li 定做）：输入条右侧麦克风（与发送钮同槽互换，
    /// 见 updateMicButtonVisibility），按住录音、松开发送、上滑取消；
    /// 未回之前与加号同门控（对方没回不显示，见 updatePlusButtonVisibility）。
    private let micButton = BearyHit44Button(type: .system)
    /// 麦克风布局：钮 32（视觉）＋右距 16，与发送钮同槽（同 trailing、
    /// 同 centerY，见 setupInputBar）；输入框右距仍锚发送钮，不随互换跳动。
    private static let micButtonSide: CGFloat = 32
    private static let micButtonTrailing: CGFloat = 16
    /// 录音条（录音中盖住整条输入栏）：红点＋计时＋实时波形＋× 取消；
    /// 上滑超阈值即待取消态（提示变“松开取消”）。
    private let recordBar = UIView()
    private let recordDotView = UIView()
    private let recordTimerLabel = UILabel()
    private let recordWaveformView = BearyVoiceWaveformView()
    private let recordHintLabel = UILabel()
    private let recordCancelButton = BearyHit44Button(type: .system)
    /// 录音态：录音器／落盘地址／开始时刻／0.1s 计时器／实时音量采样／
    /// 上滑待取消／手指仍按住（权限回包时复核）／按下时手指纵坐标。
    private var voiceRecorder: AVAudioRecorder?
    private var voiceRecordURL: URL?
    private var voiceRecordStartDate: Date?
    private var voiceRecordTimer: Timer?
    private var voiceLiveSamples: [CGFloat] = []
    private var voiceCancelArmed = false
    private var voicePressActive = false
    private var voicePressStartY: CGFloat = 0
    private var voiceRecordDotOn = true
    /// 语音上传在途（localKey 集）：同条上传中不再重复起传（与图片同口径）。
    private var voiceUploadingKeys = Set<String>()
    /// 待发语音行的本地音频地址（localKey → 录音文件 URL）：服务端行认领后即丢；
    /// 重启恢复的待发凭落盘字节（见 BearyDMStore.pendingAudioData）。
    private var pendingLocalAudio: [String: URL] = [:]
    /// 语音播放：当前播放器／在播消息键／0.1s 进度计时器／波形采样内存缓存
    ///（audioKey 或 localKey → 48 点峰值；下载音频另有磁盘缓存，见 voiceAudioCacheURL）。
    private var voicePlayer: AVAudioPlayer?
    private var voicePlayingKey: String?
    private var voicePlaybackTimer: Timer?
    private var voiceSamplesCache: [String: [CGFloat]] = [:]
    private var voiceInterruptionObserver: NSObjectProtocol?
    /// 录音常量：最长 60 秒（到点自动发）、最短 1 秒（不足作废）、
    /// 上滑取消阈值 60pt、波形显示点数 48、首次录音提示只弹一次、
    /// 计时器 0.1s 一拍、长按 0.15s 起录、按住可滑 200pt。
    private static let voiceMaxSeconds: TimeInterval = 60
    private static let voiceMinSeconds: TimeInterval = 1
    private static let voiceCancelSlideUp: CGFloat = 60
    private static let voiceWaveformBarCount = 48
    private static let voiceMeterInterval: TimeInterval = 0.1
    private static let voicePressDuration: TimeInterval = 0.15
    private static let voicePressMovement: CGFloat = 200
    private static let voiceHintShownDefaultsKey = "beary_dm_voice_hint_shown"
    private static let voicePlaceholderSamples: [CGFloat] = Array(repeating: 0.4, count: 24)
    /// 加号布局：左距 8 ＋ 钮 32 ＋ 间隙 8 ＝ 输入框左距 48（加号显示时）；
    /// 加号隐藏时输入框左距 16。多行判定的窄宽按同一口径算。
    private static let plusButtonLeading: CGFloat = 8
    private static let plusButtonSide: CGFloat = 32
    private static let plusButtonGap: CGFloat = 8
    private static let inputBoxLeadingHidden: CGFloat = 16
    /// 原图上限（日记上传同款：只放 HEIC/JPEG、5MB 以内，超了自动压）。
    private static let maxOriginalImageBytes = 5 * 1024 * 1024
    private let newMessagePill = BearyHit44Button(type: .system)
    // U5：加载失败态（空消息时）复用 BearyStateView 的动作入口（重试钮）；
    // 首载态已改骨架行（见 showingSkeleton），不再走 StateView 加载形态。
    private let loadFailedStateView = BearyStateView()
    private let placeholderLabel = BearyPlaceholderLabel.make(text: NSLocalizedString("dm.input.placeholder", comment: ""))
    /// 消息字数上限（扫查第 6 遍第 5 条收口）：与日记正文／许愿详情共用
    /// BearyCharLimit plumbing，各留自己的上限值。
    private static let messageLimit = BearyCharLimit(2000)
    private let countLabel = UILabel()
    /// 未回 3 条上限提示行（M19，2026-11-29 Li 定）：非互关且有未回己方消息时，
    /// 输入框上方常驻同一句提示（与拦截 toast 同文案，走 dm.unreplied_limit）；
    /// 对方一回／互关即隐藏。提示行浮在输入条上方、不占表高（见 updateUnrepliedHint）。
    private let unrepliedHintLabel = UILabel()
    // 左滑回复（2026-11-26 Li 定）：回复态的目标消息（有值即正在回复），
    // 输入框上方引用条（名字＋原文第一行＋× 取消）；平时高 0 不占位。
    private var replyingTo: BearyAPI.DMMessage?
    private let replyBar = UIView()
    private let replyBarNameLabel = UILabel()
    private let replyBarBodyLabel = UILabel()
    private let replyBarCloseButton = UIButton(type: .system)
    private var replyBarHeight: NSLayoutConstraint?
    private var replyBarMinHeight: NSLayoutConstraint?
    /// 字数计数在输入条内的布局约束（展示审计 G6-H9）：计数显时发送钮改钉
    /// 计数右缘、计数钉输入框右缘；计数藏时发送钮钉回输入框右缘。
    private var sendButtonLeadingToTextViewConstraint: NSLayoutConstraint?
    private var sendButtonLeadingToCountConstraint: NSLayoutConstraint?
    private var countLabelLeadingConstraint: NSLayoutConstraint?
    /// 2026-11-04 乐观发送：失败待发行的本地键集合（行侧边出 alert 图标、点按重发）。
    private var failedSendKeys = Set<String>()
    /// 审计四轮增量 03：重发在途集合——同一条消息在请求结束前只允许一次重发，
    /// 回调时清除（失败 alert 隐藏不等于底层有锁）。
    private var retryingKeys = Set<String>()
    /// 未确认待发（401/403/超时撤行后留下的记录，或重启后恢复的待发）：行留在列表里、
    /// 时间旁画时钟图标（2026-11-30：时间行不再写“· 未确认”），无重发入口
    ///（免重复发出），长按可复制正文核对。
    private var unconfirmedSendKeys = Set<String>()
    /// 本地库损坏提示只弹一次（损坏时原文件已保留备份，不再被覆盖）。
    private var didShowCorruptStoreToast = false
    /// 输入框高度约束：跟内容走（空态一行、上限五行），替代旧的 36~160 区间约束。
    private var inputTextViewHeightConstraint: NSLayoutConstraint?
    /// 多行模式切换用约束：单行时盒子右接发送钮；多行时盒子占满整行、发送钮沉到盒子下方。
    private var inputBoxTrailingNarrowConstraint: NSLayoutConstraint?
    private var inputBoxTrailingWideConstraint: NSLayoutConstraint?
    private var sendButtonTopConstraint: NSLayoutConstraint?
    private var isInputBarMultiline = false
    /// 引用卡片顶边距约束：展开时 8pt，收起时 0（卡片高 0 时不占位）。
    private var replyCardTopConstraint: NSLayoutConstraint?
    private var messages: [BearyAPI.DMMessage] = []
    // 审计：下拉刷新与翻旧消息分开加载态，不再共用同一 busy 锁静默吞刷新：
    // latestLoading = 最新页在途；olderLoading = 翻旧消息在途；
    // refreshQueued = 在途时攒下的刷新（翻旧在途时的下拉刷新、或最新页在途时
    // 的发送确认/下拉刷新），在途那次结束即补跑，不静默丢。
    private var latestLoading = false
    private var olderLoading = false
    private var refreshQueued = false
    /// 自定义下拉头（通知页同款口径）：固定高 116、藏在表内容上方，指示高按
    /// 手指行程 ×0.48 阻尼（上限 116），32pt 官方刷新图标；触发 140pt、
    /// 刷新固定 84 高、进入／收回 0.38s。
    private var isCustomPullRefreshing = false
    /// 下拉收回动画在途旗：收回动画全程仍持刷新旗，跟随侧不中途重写 pullView.frame。
    private var customPullEndInFlight = false
    /// 一次拖动的 engage 锚点：只锁一次，中途不再凭 offset/inset 阈值清掉。
    private var pullEngageTranslation: CGFloat?
    private var newMessagePillBottomConstraint: NSLayoutConstraint?
    /// iPad 600 居中列（M11，全站同口径，见 BearyPlusBenefitsViewController）：
    /// 宽 ≥821 时聊天列表＋输入条收成 600 居中列，≤820 全宽；两组只激活一组，
    /// 切换在 viewDidLayoutSubviews 里整组开关，状态不变不开关，避免布局循环。
    private var tableViewNarrowLeading: NSLayoutConstraint?
    private var tableViewNarrowTrailing: NSLayoutConstraint?
    private var tableViewWideWidth: NSLayoutConstraint?
    private var tableViewWideCenterX: NSLayoutConstraint?
    private var inputBarNarrowLeading: NSLayoutConstraint?
    private var inputBarNarrowTrailing: NSLayoutConstraint?
    private var inputBarWideWidth: NSLayoutConstraint?
    private var inputBarWideCenterX: NSLayoutConstraint?
    private var contentIsWide = false
    /// A6：未读新消息计数——用户读旧消息时回包新到的对方消息数累积于此，
    /// pill 文案即由此出（"N 条新消息"）；回到到底部/点按 pill 即清零。
    private var pendingNewMessageCount = 0
    /// 翻旧加载态浮标：加载中显“正在加载更早消息…”（转圈），失败显
    /// “加载失败，点按重试”（点按即重试）；平时隐藏。浮在列表顶部，
    /// 不占表高、不进 contentSize，锚点计算不受影响。
    private let olderLoadingView = OlderLoadingHitView()
    private let olderLoadingSpinner = UIActivityIndicatorView(style: .medium)
    private let olderLoadingLabel = UILabel()
    private var olderLoadFailed = false
    private var hasMoreOlder = false
    /// 翻旧失败自动重试一次（约 1 秒后静默重拉）：失败即约一次，
    /// 成功或手动翻旧／滚动到顶重拉即清零；定时器只持 weak self。
    private var olderAutoRetryWorkItem: DispatchWorkItem?
    private var olderAutoRetryUsed = false
    private var loadFailed = false
    private var sessionClosed = false
    private var didMarkRead = false
    /// 标已读请求在途（防到底触发点多路并发重复 POST：成功置 didMarkRead，
    /// 失败清在途，下次到底再试）。
    private var markReadInFlight = false
    /// 本页私信本地文件的账号（进页时捕获，切号后仍写原账号文件，不串号）。
    /// 只固定写盘位置不够：拉取用的当前会话在切号后已是新号，旧回包仍会
    /// 按原账号写盘——故本页另钉住会话代次（见 identityGeneration），
    /// 拉取/发送/标已读的每次请求与回包都校验页面身份。
    private let storeAccountId: Int?
    /// 建页时钉住的会话代次（BearyAPI.authEpoch，与 SessionManager 的
    /// sessionGeneration 同步推进：退出/401 清态/切号/同号重登均 +1）。
    /// 与 storeAccountId 共同构成页面身份：账号不可变；同一账号重登或
    /// 取消恢复造成代次变化时只续绑代次（见 ensureIdentityCurrent），
    /// 账号变化则关页。
    private var identityGeneration: Int
    /// 切号关页进行中（防通知与入口守卫重复触发两次关页）。
    private var isClosingForIdentityChange = false
    /// 待发记录落盘中的提交锁（第七轮①）：只覆盖 savePending 回调前的
    /// 落盘阶段——落盘是异步的，清空输入与发网请求都在回调里，锁未覆盖
    /// 时连点会生成两个 localKey 各走一次 sendDM。落盘确认后即释放，
    /// 网请求在途不持锁，正常连续发送不同消息不受影响。
    private var isPersistingSend = false
    /// 输入版本号（第七轮②）：用户每次改输入 +1；发送时捕获当时版本，
    /// 落盘回调只在版本未变、且当前内容仍是本次发送的正文时才清空——
    /// 落盘期间用户又打的字不属于本次发送，不得无条件清空。
    private var inputVersion = 0
    /// 对方不接受私信（can=false 或 403 dm_not_allowed）：页顶横幅 + 禁用输入。
    private var dmNotAllowed = false
    private let permBannerView = UIView()
    private let permBannerLabel = UILabel()
    private var permBannerHeight: NSLayoutConstraint?
    /// 横幅显示时的最小高（36，沿用现行默认高度）；隐藏时由 permBannerHeight（=0）收起。
    private var permBannerMinHeight: NSLayoutConstraint?
    private var lastMarkedReadMessageId: Int?

    // MARK: - 会话内本机搜索（第二批体验检查第 12 项）
    /// 只搜本设备已有的消息（本地库＋待发），不联网；结果显示日期与关键词
    /// 附近的片段，点按跳回原消息保留上下文。
    private let searchButton = UIButton(type: .system)
    private let searchContainer = UIView()
    private var searchContainerHeight: NSLayoutConstraint?
    private let searchFieldBox = UIView()
    private let searchField = UITextField()
    private let searchCancelButton = UIButton(type: .system)
    private let searchHintLabel = UILabel()
    private let searchResultsTableView = UITableView(frame: .zero, style: .plain)
    private let searchEmptyLabel = UILabel()
    private var searchResults: [BearyAPI.DMMessage] = []
    private var searchGeneration = 0

    init(peer: BearyAPI.FriendUser) {
        self.peer = peer
        self.storeAccountId = SessionManager.shared.currentUser?.id
        self.identityGeneration = BearyAPI.shared.authEpoch
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg

        // 共用件 BearyTopBar：返回＋对方昵称标题走共享件；右侧搜索钮仍由
        // 本页加进栏里（见下），标题尾缘收到搜索钮左侧。原关闭钮是普通
        // UIButton(.system)，换件后变 BearyHit44Button，热区变大是预期效果。
        let topBarTitle = (peer.displayName?.isEmpty == false) ? peer.displayName! : NSLocalizedString("emote.posters.fallback_display_name", comment: "")
        let topBar = BearyTopBar(title: topBarTitle, onBack: { [weak self] in
            self?.closeTapped()
        })
        view.addSubview(topBar)
        // 会话内搜索入口：顶栏右侧放大镜（与返回钮同款 44 热区），点按展开搜索栏。
        searchButton.translatesAutoresizingMaskIntoConstraints = false
        searchButton.setImage(BearyIconImages.image(named: "icon_search", pointSize: 24), for: .normal)
        searchButton.tintColor = BearyColors.ink
        searchButton.accessibilityLabel = "搜索聊天记录"
        searchButton.addTarget(self, action: #selector(searchButtonTapped), for: .touchUpInside)
        searchButton.bearyAddPressFeedback()
        topBar.addSubview(searchButton)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = BearyColors.bg
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.delegate = self
        tableView.dataSource = self
        tableView.register(BearyDMMessageCell.self, forCellReuseIdentifier: "dmMessageCell")
        tableView.register(BearyDMChatSkeletonCell.self, forCellReuseIdentifier: BearyDMChatSkeletonCell.reuseIdentifier)
        tableView.addSubview(pullView)
        view.addSubview(tableView)

        // 点记录区收键盘：轻点消息列表即收起键盘；cancelsTouchesInView=false，
        // 气泡点按、链接点按等原有手势不受影响；只做点按收起，不加拖动收起。
        let messageAreaTap = UITapGestureRecognizer(target: self, action: #selector(messageAreaTapped))
        messageAreaTap.cancelsTouchesInView = false
        tableView.addGestureRecognizer(messageAreaTap)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = BearyColors.gray
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)

        // 输入条：左侧加号（私信发图，人人可用）＋输入框盒子＋发送钮；
        // 发送钮墨色 pill，空输入时禁用。
        inputBar.translatesAutoresizingMaskIntoConstraints = false
        // 输入条底改系统液态玻璃（2026-11-30 Li 定，跟 Muse 输入栏一样）：
        // 条本身透明、顶线去掉，玻璃落整条（底栏衬底口径）与输入框盒子两处；
        // 列表从条底伸上来，消息从玻璃后方透出来。布局、圆角、内边距、
        // 键盘跟随、发送钮、加号显隐一律不动。
        inputBar.backgroundColor = .clear
        view.addSubview(inputBar)
        let inputBarGlassView = BearyGlass.effectView(tint: BearyGlass.neutralTint)
        inputBarGlassView.translatesAutoresizingMaskIntoConstraints = false
        inputBar.addSubview(inputBarGlassView)
        NSLayoutConstraint.activate([
            inputBarGlassView.topAnchor.constraint(equalTo: inputBar.topAnchor),
            inputBarGlassView.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor),
            inputBarGlassView.leadingAnchor.constraint(equalTo: inputBar.leadingAnchor),
            inputBarGlassView.trailingAnchor.constraint(equalTo: inputBar.trailingAnchor),
        ])
        // 输入框盒子（预览 v11 的胶囊输入框）：系统玻璃底（BearyGlass 中性配方，
        // iOS 26+ 为 UIGlassEffect、低版本降级系统毛玻璃）＋半圆胶囊，
        // 内装引用卡片（上）与输入框（下）；圆角由盒子提供，输入框本身透明无圆角。
        // 玻璃钉满盒子、随盒子多行长高；盒子 clipsToBounds 裁出圆角。
        // 胶囊半径 = 盒子高的一半，见 updateInputBoxCapsule（布局后重算）。
        inputBoxView.translatesAutoresizingMaskIntoConstraints = false
        inputBoxView.backgroundColor = .clear
        inputBoxView.clipsToBounds = true
        let inputBoxGlassView = BearyGlass.effectView(tint: BearyGlass.neutralTint)
        inputBoxGlassView.translatesAutoresizingMaskIntoConstraints = false
        inputBoxView.addSubview(inputBoxGlassView)
        NSLayoutConstraint.activate([
            inputBoxGlassView.topAnchor.constraint(equalTo: inputBoxView.topAnchor),
            inputBoxGlassView.bottomAnchor.constraint(equalTo: inputBoxView.bottomAnchor),
            inputBoxGlassView.leadingAnchor.constraint(equalTo: inputBoxView.leadingAnchor),
            inputBoxGlassView.trailingAnchor.constraint(equalTo: inputBoxView.trailingAnchor),
        ])
        inputBar.addSubview(inputBoxView)
        // 胶囊描边：盒子与整条同块中性玻璃、边界隐身，1pt line 描边把
        // 胶囊边框出来。描边须盖在玻璃之上——玻璃会盖住盒子自身的 layer 边框，
        // 故单立一层只画边的 overlay（透明底、不接手势、不挡字：文本左右各留
        // 10pt、引用卡左右各留 8pt，描边只在最边缘 1pt）。overlay 各边内收
        // 0.5pt，让整条 1pt 描边都落在盒子内（盒子 clipsToBounds 会裁掉外沿半pt）。
        // 圆角与盒子同值，见 updateInputBoxCapsule；色走动态边框入口，深浅切换自动重解。
        inputBoxBorderView.translatesAutoresizingMaskIntoConstraints = false
        inputBoxBorderView.backgroundColor = .clear
        inputBoxBorderView.isUserInteractionEnabled = false
        inputBoxBorderView.layer.borderWidth = 1
        inputBoxBorderView.layer.bearyDynamicBorderColor = BearyColors.line
        inputBoxView.addSubview(inputBoxBorderView)
        NSLayoutConstraint.activate([
            inputBoxBorderView.topAnchor.constraint(equalTo: inputBoxView.topAnchor, constant: 0.5),
            inputBoxBorderView.bottomAnchor.constraint(equalTo: inputBoxView.bottomAnchor, constant: -0.5),
            inputBoxBorderView.leadingAnchor.constraint(equalTo: inputBoxView.leadingAnchor, constant: 0.5),
            inputBoxBorderView.trailingAnchor.constraint(equalTo: inputBoxView.trailingAnchor, constant: -0.5),
        ])
        inputTextView.translatesAutoresizingMaskIntoConstraints = false
        inputTextView.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        inputTextView.adjustsFontForContentSizeCategory = true
        inputTextView.textColor = BearyColors.ink
        inputTextView.backgroundColor = .clear
        inputTextView.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        inputTextView.delegate = self
        inputTextView.isScrollEnabled = true
        inputBoxView.addSubview(inputTextView)
        // 审计：输入框占位（空输入时显，见 updateInputChrome）。
        inputTextView.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.topAnchor.constraint(equalTo: inputTextView.topAnchor, constant: 8),
            placeholderLabel.leadingAnchor.constraint(equalTo: inputTextView.leadingAnchor, constant: 15),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: inputTextView.trailingAnchor, constant: -10),
        ])
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.setTitle("发送", for: .normal)
        sendButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))
        sendButton.titleLabel?.adjustsFontForContentSizeCategory = true
        sendButton.setTitleColor(BearyColors.bg, for: .normal)
        sendButton.backgroundColor = BearyColors.ink
        sendButton.layer.cornerRadius = 16
        sendButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 16, bottom: 6, right: 16)
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        sendButton.bearyAddPressFeedback()
        sendButton.isEnabled = false
        sendButton.alpha = 0.6
        inputBar.addSubview(sendButton)
        // 私信发图加号：32pt 钮身＋24pt 官方 icon_plus，热区由 BearyHit44Button
        // 扩到 44；默认显示（fail-open：互关状态未查到前不藏按钮，查到非互关
        // 且对方未回时才藏，见 updatePlusButtonVisibility）。
        plusButton.translatesAutoresizingMaskIntoConstraints = false
        plusButton.setImage(BearyIconImages.image(named: "icon_plus", pointSize: 24), for: .normal)
        plusButton.tintColor = BearyColors.ink
        plusButton.accessibilityLabel = NSLocalizedString("dm.image.add_photo", comment: "")
        plusButton.addTarget(self, action: #selector(plusButtonTapped), for: .touchUpInside)
        plusButton.bearyAddPressFeedback()
        inputBar.addSubview(plusButton)
        // 私信语音（2026-12-02）：麦克风与发送钮同槽互换（没打字显麦克风，
        // 一打字变发送钮，见 updateSendButton；未回门控与加号同款，见
        // updatePlusButtonVisibility）。按住录音（长按手势，见 voiceMicLongPressed）。
        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.setImage(BearyIconImages.image(named: "icon_mic", pointSize: 24), for: .normal)
        micButton.tintColor = BearyColors.ink
        micButton.accessibilityLabel = NSLocalizedString("dm.voice.mic_a11y", comment: "")
        micButton.bearyAddPressFeedback()
        micButton.isHidden = true
        let micLongPress = UILongPressGestureRecognizer(target: self, action: #selector(voiceMicLongPressed(_:)))
        micLongPress.minimumPressDuration = Self.voicePressDuration
        micLongPress.allowableMovement = Self.voicePressMovement
        micButton.addGestureRecognizer(micLongPress)
        inputBar.addSubview(micButton)
        // 录音条：平时隐藏，录音中盖住整条输入栏（红点＋计时＋实时波形＋
        // 提示＋× 取消）；提示平时“松开手指，发送语音 · 上滑取消”，
        // 上滑超阈值变“松开取消”。
        recordBar.translatesAutoresizingMaskIntoConstraints = false
        recordBar.backgroundColor = BearyColors.surface2
        recordBar.isHidden = true
        inputBar.addSubview(recordBar)
        recordDotView.translatesAutoresizingMaskIntoConstraints = false
        recordDotView.backgroundColor = BearyColors.red
        recordDotView.layer.cornerRadius = 999
        recordBar.addSubview(recordDotView)
        recordTimerLabel.translatesAutoresizingMaskIntoConstraints = false
        recordTimerLabel.font = BearyDynamicType.secondaryFont()
        recordTimerLabel.adjustsFontForContentSizeCategory = true
        recordTimerLabel.textColor = BearyColors.ink
        recordTimerLabel.text = "0:00"
        recordBar.addSubview(recordTimerLabel)
        recordWaveformView.translatesAutoresizingMaskIntoConstraints = false
        recordWaveformView.playedColor = BearyColors.ink
        recordWaveformView.unplayedColor = BearyColors.ink
        recordBar.addSubview(recordWaveformView)
        recordHintLabel.translatesAutoresizingMaskIntoConstraints = false
        recordHintLabel.font = BearyDynamicType.captionFont()
        recordHintLabel.adjustsFontForContentSizeCategory = true
        recordHintLabel.textColor = BearyColors.gray
        recordHintLabel.text = NSLocalizedString("dm.voice.recording_hint", comment: "")
        recordHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        recordBar.addSubview(recordHintLabel)
        recordCancelButton.translatesAutoresizingMaskIntoConstraints = false
        recordCancelButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        recordCancelButton.tintColor = BearyColors.ink
        recordCancelButton.addTarget(self, action: #selector(voiceRecordCancelTapped), for: .touchUpInside)
        recordCancelButton.bearyAddPressFeedback()
        recordBar.addSubview(recordCancelButton)
        // 左滑回复引用条（2026-11-26 Li 定，2026-11-27 改版合进输入框）：
        // 平时高 0 不占位，回复态展开；名字＋原文第一行＋× 取消，点 × 只关条、不动键盘。
        // 卡片内嵌在输入框盒子内：四边留 8pt、圆角 16（预览 v11 定版，与 DM 发送钮同值）、
        // 微明度底（hov：深白 8%／浅黑 6%——surface 档里没有比 surface2 更亮的深色档，
        // surface1 深色反而更暗；hov 是与预览白 6%／黑 4.5% 最接近的现成 token）。
        // 高度走内容（名字 13 semibold＋正文 13＋上下各 8），最低 52（见 replyBarMinHeight）。
        replyBar.translatesAutoresizingMaskIntoConstraints = false
        replyBar.backgroundColor = BearyColors.hov
        replyBar.layer.cornerRadius = 16 // beary-lint: allow
        replyBar.clipsToBounds = true
        replyBar.isHidden = true
        inputBoxView.addSubview(replyBar)
        replyBarNameLabel.translatesAutoresizingMaskIntoConstraints = false
        replyBarNameLabel.font = BearyDynamicType.buttonSmallFont()
        replyBarNameLabel.adjustsFontForContentSizeCategory = true
        replyBarNameLabel.textColor = BearyColors.ink
        replyBar.addSubview(replyBarNameLabel)
        replyBarBodyLabel.translatesAutoresizingMaskIntoConstraints = false
        replyBarBodyLabel.font = BearyDynamicType.secondaryFont()
        replyBarBodyLabel.adjustsFontForContentSizeCategory = true
        replyBarBodyLabel.textColor = BearyColors.gray
        replyBarBodyLabel.numberOfLines = 1
        replyBarBodyLabel.lineBreakMode = .byTruncatingTail
        replyBar.addSubview(replyBarBodyLabel)
        replyBarCloseButton.translatesAutoresizingMaskIntoConstraints = false
        replyBarCloseButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        replyBarCloseButton.tintColor = BearyColors.gray
        replyBarCloseButton.accessibilityLabel = NSLocalizedString("dm.reply.cancel_reply", comment: "")
        replyBarCloseButton.addTarget(self, action: #selector(replyBarCloseTapped), for: .touchUpInside)
        replyBarCloseButton.bearyAddPressFeedback()
        replyBar.addSubview(replyBarCloseButton)
        replyBarHeight = replyBar.heightAnchor.constraint(equalToConstant: 0)
        replyBarHeight?.isActive = true
        replyBarMinHeight = replyBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        replyBarMinHeight?.isActive = false
        replyCardTopConstraint = replyBar.topAnchor.constraint(equalTo: inputBoxView.topAnchor, constant: 0)
        replyCardTopConstraint?.isActive = true
        // 名字／正文上下内边距用 defaultHigh：收起时 0 高约束优先、
        // 它静默让位，不报约束冲突；展开时无竞争的定高约束，条高由内容＋
        // 上下各 8 撑起，不低于 52（与权限横幅同款收起口径）。
        let replyBarNameTop = replyBarNameLabel.topAnchor.constraint(equalTo: replyBar.topAnchor, constant: 8)
        replyBarNameTop.priority = .defaultHigh
        let replyBarBodyBottom = replyBarBodyLabel.bottomAnchor.constraint(equalTo: replyBar.bottomAnchor, constant: -8)
        replyBarBodyBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            replyBar.leadingAnchor.constraint(equalTo: inputBoxView.leadingAnchor, constant: 8),
            replyBar.trailingAnchor.constraint(equalTo: inputBoxView.trailingAnchor, constant: -8),
            replyBarNameTop,
            replyBarNameLabel.leadingAnchor.constraint(equalTo: replyBar.leadingAnchor, constant: 12),
            replyBarNameLabel.trailingAnchor.constraint(equalTo: replyBarCloseButton.leadingAnchor, constant: -8),
            replyBarBodyLabel.topAnchor.constraint(equalTo: replyBarNameLabel.bottomAnchor, constant: 2),
            replyBarBodyLabel.leadingAnchor.constraint(equalTo: replyBarNameLabel.leadingAnchor),
            replyBarBodyLabel.trailingAnchor.constraint(equalTo: replyBarNameLabel.trailingAnchor),
            replyBarBodyBottom,
            replyBarCloseButton.trailingAnchor.constraint(equalTo: replyBar.trailingAnchor, constant: -8),
            replyBarCloseButton.centerYAnchor.constraint(equalTo: replyBar.centerYAnchor),
            replyBarCloseButton.widthAnchor.constraint(equalToConstant: 44),
            replyBarCloseButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 审计：接近 2000 字实时计数（仅 ≥1800 字出现）与“新消息”pill。
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.numberFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.gray
        countLabel.isHidden = true
        // 展示审计 G6-H9：计数收进输入条内（输入框与发送钮之间），输入条上方
        // 只留「新消息」pill 一层浮层；计数出现时 pill 不再上移。
        inputBar.addSubview(countLabel)
        newMessagePill.translatesAutoresizingMaskIntoConstraints = false
        newMessagePill.setTitle("新消息", for: .normal)
        newMessagePill.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        newMessagePill.titleLabel?.adjustsFontForContentSizeCategory = true
        newMessagePill.setTitleColor(BearyColors.bg, for: .normal)
        newMessagePill.backgroundColor = BearyColors.ink
        newMessagePill.layer.cornerRadius = 16
        newMessagePill.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        newMessagePill.isHidden = true
        newMessagePill.addTarget(self, action: #selector(newMessagePillTapped), for: .touchUpInside)
        newMessagePill.bearyAddPressFeedback()
        view.addSubview(newMessagePill)
        // 计数在输入条内：纵向与发送钮同中线；横向约束见 updateInputChrome
        // 随显隐切换（G6-H9）；隐藏时低优先级 trailing 兜底定位，不挤输入框。
        let countFallbackTrailing = countLabel.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8)
        countFallbackTrailing.priority = .defaultLow
        NSLayoutConstraint.activate([
            countLabel.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            countFallbackTrailing,
            newMessagePill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            newMessagePill.heightAnchor.constraint(equalToConstant: 32),
        ])
        sendButtonLeadingToCountConstraint = sendButton.leadingAnchor.constraint(equalTo: countLabel.trailingAnchor, constant: 8)
        countLabelLeadingConstraint = countLabel.leadingAnchor.constraint(equalTo: inputTextView.trailingAnchor, constant: 8)
        newMessagePillBottomConstraint = newMessagePill.bottomAnchor.constraint(equalTo: inputBar.topAnchor, constant: -8)
        newMessagePillBottomConstraint?.isActive = true
        // 未回提示行（M19）：与拦截 toast 同文案，浮在输入条上方、水平居中；
        // 平时隐藏，显隐见 updateUnrepliedHint。
        unrepliedHintLabel.translatesAutoresizingMaskIntoConstraints = false
        unrepliedHintLabel.font = BearyDynamicType.secondaryFont()
        unrepliedHintLabel.adjustsFontForContentSizeCategory = true
        unrepliedHintLabel.textColor = BearyColors.gray
        unrepliedHintLabel.text = NSLocalizedString("dm.unreplied_limit", comment: "")
        unrepliedHintLabel.isHidden = true
        view.addSubview(unrepliedHintLabel)
        NSLayoutConstraint.activate([
            unrepliedHintLabel.bottomAnchor.constraint(equalTo: inputBar.topAnchor, constant: -8),
            unrepliedHintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ])
        // 翻旧加载态浮标（见声明处注释）：悬在列表顶部，不占表高。
        olderLoadingView.translatesAutoresizingMaskIntoConstraints = false
        olderLoadingView.backgroundColor = BearyColors.ink
        olderLoadingView.layer.cornerRadius = 16
        olderLoadingView.isHidden = true
        olderLoadingView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(olderLoadingViewTapped)))
        olderLoadingView.bearyAddRowPressFeedback()
        // 读屏入口：与点按同一方法，VoiceOver 双击即重试（见 OlderLoadingHitView）。
        olderLoadingView.accessibilityTraits = .button
        olderLoadingView.onActivate = { [weak self] in self?.olderLoadingViewTapped() }
        view.addSubview(olderLoadingView)
        olderLoadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        olderLoadingSpinner.color = BearyColors.bg
        olderLoadingView.addSubview(olderLoadingSpinner)
        olderLoadingLabel.translatesAutoresizingMaskIntoConstraints = false
        olderLoadingLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        olderLoadingLabel.adjustsFontForContentSizeCategory = true
        olderLoadingLabel.textColor = BearyColors.bg
        olderLoadingLabel.text = "正在加载更早消息…"
        olderLoadingView.addSubview(olderLoadingLabel)
        NSLayoutConstraint.activate([
            olderLoadingView.topAnchor.constraint(equalTo: tableView.topAnchor, constant: 8),
            olderLoadingView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            olderLoadingView.heightAnchor.constraint(equalToConstant: 32),
            olderLoadingSpinner.leadingAnchor.constraint(equalTo: olderLoadingView.leadingAnchor, constant: 16),
            olderLoadingSpinner.centerYAnchor.constraint(equalTo: olderLoadingView.centerYAnchor),
            olderLoadingLabel.leadingAnchor.constraint(equalTo: olderLoadingSpinner.trailingAnchor, constant: 8),
            olderLoadingLabel.trailingAnchor.constraint(equalTo: olderLoadingView.trailingAnchor, constant: -16),
            olderLoadingLabel.centerYAnchor.constraint(equalTo: olderLoadingView.centerYAnchor),
        ])

        // 搜索栏容器先入树：权限横幅的 top 约束锚在 searchContainer.bottom，
        // 约束激活时两者须已有共同祖先，否则抛 "The view hierarchy is not
        // prepared for the constraint" 致闪退；其余搭建仍在下方搜索栏一段。
        searchContainer.translatesAutoresizingMaskIntoConstraints = false
        searchContainer.isHidden = true
        view.addSubview(searchContainer)

        // 私信权限横幅：对方不接受私信时出现，平时高 0 不占位。
        // 显示时至少 36（沿用现行默认高度），文字随字号/窄宽度换行时横幅跟随增高；
        // 上下内边距约束用 defaultHigh：隐藏时收起约束（=0，required）优先，横幅干净归零，
        // 显示时无竞争的定高约束，横幅由文字高度 + 上下各 8 撑起，不低于 36。
        permBannerView.translatesAutoresizingMaskIntoConstraints = false
        permBannerView.backgroundColor = BearyColors.surface2
        permBannerView.isHidden = true
        view.addSubview(permBannerView)
        permBannerLabel.translatesAutoresizingMaskIntoConstraints = false
        permBannerLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        permBannerLabel.adjustsFontForContentSizeCategory = true
        permBannerLabel.numberOfLines = 0
        permBannerLabel.textColor = BearyColors.gray
        permBannerLabel.textAlignment = .center
        permBannerLabel.text = "对方目前不接受你的私信"
        permBannerView.addSubview(permBannerLabel)
        permBannerHeight = permBannerView.heightAnchor.constraint(equalToConstant: 0)
        permBannerHeight?.isActive = true
        permBannerMinHeight = permBannerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        permBannerMinHeight?.isActive = false
        let permBannerLabelTop = permBannerLabel.topAnchor.constraint(equalTo: permBannerView.topAnchor, constant: 8)
        permBannerLabelTop.priority = .defaultHigh
        let permBannerLabelBottom = permBannerLabel.bottomAnchor.constraint(equalTo: permBannerView.bottomAnchor, constant: -8)
        permBannerLabelBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            permBannerView.topAnchor.constraint(equalTo: searchContainer.bottomAnchor),
            permBannerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            permBannerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            permBannerLabel.leadingAnchor.constraint(equalTo: permBannerView.leadingAnchor, constant: 16),
            permBannerLabel.trailingAnchor.constraint(equalTo: permBannerView.trailingAnchor, constant: -16),
            permBannerLabelTop,
            permBannerLabelBottom,
        ])

        // U5：失败态 StateView（仅空消息时显，与 emptyLabel 同槽位居中、互斥）。
        loadFailedStateView.translatesAutoresizingMaskIntoConstraints = false
        loadFailedStateView.isHidden = true
        view.addSubview(loadFailedStateView)
        NSLayoutConstraint.activate([
            loadFailedStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadFailedStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            loadFailedStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            loadFailedStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
        ])
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        view.addSubview(emptyStateView)
        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
        ])

        // 审计第 26 项第 1 项：会话失效遮罩（见声明处注释）。最后加进视图层级，
        // 盖在列表/输入条/pill/空态之上；默认隐藏，进页时按当前登录态定初始显隐。
        sessionMaskView.translatesAutoresizingMaskIntoConstraints = false
        sessionMaskView.backgroundColor = BearyColors.bg
        sessionMaskView.isHidden = true
        view.addSubview(sessionMaskView)
        NSLayoutConstraint.activate([
            sessionMaskView.topAnchor.constraint(equalTo: tableView.topAnchor),
            sessionMaskView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sessionMaskView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sessionMaskView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        updateSessionMask()

        // 2026-11-04 键盘跟随：输入条底直接锚系统 keyboardLayoutGuide 顶——
        // 贴底键盘弹起时输入条底恰贴键盘顶、跟系统动画走；浮动键盘不占底部，
        // guide 高为 0，输入条留在底部不动；旧手算 constant（applyKeyboard）
        // 随旧帧、键盘帧与输入条相交门等手工口径一并废弃。
        inputBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor).isActive = true
        // iPad 600 居中列（M11）：窄／宽两组只激活一组，初始全宽；
        // 切换见 viewDidLayoutSubviews。
        tableViewNarrowLeading = tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        tableViewNarrowTrailing = tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        tableViewWideWidth = tableView.widthAnchor.constraint(equalToConstant: 600)
        tableViewWideCenterX = tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        inputBarNarrowLeading = inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        inputBarNarrowTrailing = inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        inputBarWideWidth = inputBar.widthAnchor.constraint(equalToConstant: 600)
        inputBarWideCenterX = inputBar.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        tableViewNarrowLeading?.isActive = true
        tableViewNarrowTrailing?.isActive = true
        inputBarNarrowLeading?.isActive = true
        inputBarNarrowTrailing?.isActive = true
        // 输入框初始一行高；后续由 updateInputTextViewHeight 按内容修正。
        inputTextViewHeightConstraint = inputTextView.heightAnchor.constraint(equalToConstant: 36)
        inputTextViewHeightConstraint?.isActive = true
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            searchButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            searchButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            searchButton.widthAnchor.constraint(equalToConstant: 44),
            searchButton.heightAnchor.constraint(equalToConstant: 44),
            // 审计：居中标题加左右限位，小屏＋大字体时不与返回钮重叠（超长截断）。
            // 件内已有尾缘 ≤ 栏右 −16，本条收到搜索钮左侧、更紧，起作用的是本条。
            topBar.titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: searchButton.leadingAnchor, constant: -8),
            tableView.topAnchor.constraint(equalTo: permBannerView.bottomAnchor),
            // 玻璃输入条（2026-11-30）：列表伸到条底、从玻璃后方透出来；
            // 底部预留走 contentInset.bottom（见 updateNewMessagePillLayout），
            // 末条消息仍能滚到条上方；键盘升起时条贴键盘顶、列表底边同在键盘顶。
            tableView.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
            // 输入框盒子：顶／底各留 9pt；横向安全区：竖屏 safeArea 左右为 0、与原 16 内距一致；
            // 横屏时输入框不再贴圆角/刘海边缘。inputBar 本身仍铺满宽度（背景已改透明、顶线已去掉），
            // 只让盒子与发送钮的横向边界让出安全区。盒子内：引用卡片在上、输入框在下。
            // 盒子左距走加号换挡约束（显示时接加号右 8、隐藏时接安全区左 16，见下）。
            inputBoxView.topAnchor.constraint(equalTo: inputBar.topAnchor, constant: 9),
            inputBoxView.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor, constant: -9),
            // 输入框高度走 inputTextViewHeightConstraint（空态一行、上限五行，见 updateInputTextViewHeight）；
            // 旧的 36~160 区间约束不给确定高度，空态会被布局落到高处，故不再保留。
            inputTextView.topAnchor.constraint(equalTo: replyBar.bottomAnchor),
            inputTextView.leadingAnchor.constraint(equalTo: inputBoxView.leadingAnchor),
            inputTextView.trailingAnchor.constraint(equalTo: inputBoxView.trailingAnchor),
            inputTextView.bottomAnchor.constraint(equalTo: inputBoxView.bottomAnchor),
            // 输入条收窄时发送钮跟输入条走（锚输入条安全区；iPad 安全区横向为 0，
            // 与原锚 view 安全区在全宽时等价，见 M11）。
            sendButton.trailingAnchor.constraint(equalTo: inputBar.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            sendButton.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor, constant: -9),
            // V6：发送钮改最小高度 32——常规字号视觉仍 32，大字号下字高超 32 时钮随内容长高不截字。
            sendButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
        // 发送钮定宽，输入框吃余量：三段链此前无任何显式宽度约束，发送钮吃掉全部余量
        // （实测 240pt，内在宽仅约 60pt：标题“发送”14pt semibold 约 28pt＋左右各 16 内距），
        // 输入框被钉在占位符下限约 85pt。≥60＋required hugging 可随超大字号长高、不截字。
        sendButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        inputBoxView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // 多行模式切换用约束（见 updateInputBarMultilineMode）：单行时盒子右接发送钮；
        // 多行时盒子占满整行、发送钮沉到盒子下方。初始单行。
        inputBoxTrailingNarrowConstraint = inputBoxView.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8)
        inputBoxTrailingNarrowConstraint?.isActive = true
        inputBoxTrailingWideConstraint = inputBoxView.trailingAnchor.constraint(equalTo: inputBar.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        inputBoxTrailingWideConstraint?.isActive = false
        sendButtonTopConstraint = sendButton.topAnchor.constraint(equalTo: inputBoxView.bottomAnchor, constant: 8)
        sendButtonTopConstraint?.isActive = false
        // 加号换挡用约束（见 updatePlusButtonVisibility）：显示时盒子左接加号右 8，
        // 隐藏时盒子左接安全区左 16。加号锚在输入条左下（与发送钮同底），多行时
        // 与沉到底部的发送钮同行分列左右，不与盒子重叠。初始显示。
        inputBoxLeadingWithPlusConstraint = inputBoxView.leadingAnchor.constraint(equalTo: plusButton.trailingAnchor, constant: Self.plusButtonGap)
        inputBoxLeadingWithPlusConstraint?.isActive = true
        inputBoxLeadingNoPlusConstraint = inputBoxView.leadingAnchor.constraint(equalTo: inputBar.safeAreaLayoutGuide.leadingAnchor, constant: Self.inputBoxLeadingHidden)
        inputBoxLeadingNoPlusConstraint?.isActive = false
        NSLayoutConstraint.activate([
            plusButton.leadingAnchor.constraint(equalTo: inputBar.safeAreaLayoutGuide.leadingAnchor, constant: Self.plusButtonLeading),
            plusButton.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor, constant: -9),
            plusButton.widthAnchor.constraint(equalToConstant: Self.plusButtonSide),
            plusButton.heightAnchor.constraint(equalToConstant: Self.plusButtonSide),
        ])
        // 发送钮左缘走存储约束（G6-H9：计数显时改钉计数右缘，藏时钉回输入框右缘）。
        // 变基适配：此处只建不激活——单行态盒子宽链已等价定住发送钮左缘，多行态再钉会与宽链打架；
        // 显隐切换统一由 updateCountConstraints 按单行／多行态定。
        sendButtonLeadingToTextViewConstraint = sendButton.leadingAnchor.constraint(equalTo: inputTextView.trailingAnchor, constant: 8)
        // 麦克风与发送钮同槽：同 trailing、同 centerY（多行沉底时同沉），
        // 互换只改显隐、不改布局（见 updateSendButton）。
        // 录音条盖满输入栏：红点＋计时在左、波形居中、提示＋× 在右；
        // 波形至少 40pt 宽，窄屏时提示先截断（压缩抗性已调低）。
        NSLayoutConstraint.activate([
            micButton.trailingAnchor.constraint(equalTo: inputBar.safeAreaLayoutGuide.trailingAnchor, constant: -Self.micButtonTrailing),
            micButton.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: Self.micButtonSide),
            micButton.heightAnchor.constraint(equalToConstant: Self.micButtonSide),
            recordBar.topAnchor.constraint(equalTo: inputBar.topAnchor),
            recordBar.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor),
            recordBar.leadingAnchor.constraint(equalTo: inputBar.leadingAnchor),
            recordBar.trailingAnchor.constraint(equalTo: inputBar.trailingAnchor),
            recordDotView.widthAnchor.constraint(equalToConstant: 12),
            recordDotView.heightAnchor.constraint(equalToConstant: 12),
            recordDotView.leadingAnchor.constraint(equalTo: recordBar.leadingAnchor, constant: 16),
            recordDotView.centerYAnchor.constraint(equalTo: recordBar.centerYAnchor),
            recordTimerLabel.leadingAnchor.constraint(equalTo: recordDotView.trailingAnchor, constant: 8),
            recordTimerLabel.centerYAnchor.constraint(equalTo: recordBar.centerYAnchor),
            recordWaveformView.leadingAnchor.constraint(equalTo: recordTimerLabel.trailingAnchor, constant: 8),
            recordWaveformView.centerYAnchor.constraint(equalTo: recordBar.centerYAnchor),
            recordWaveformView.heightAnchor.constraint(equalToConstant: 28),
            recordWaveformView.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            recordHintLabel.leadingAnchor.constraint(equalTo: recordWaveformView.trailingAnchor, constant: 8),
            recordHintLabel.centerYAnchor.constraint(equalTo: recordBar.centerYAnchor),
            recordHintLabel.trailingAnchor.constraint(equalTo: recordCancelButton.leadingAnchor, constant: -8),
            recordCancelButton.trailingAnchor.constraint(equalTo: recordBar.trailingAnchor, constant: -8),
            recordCancelButton.centerYAnchor.constraint(equalTo: recordBar.centerYAnchor),
            recordCancelButton.widthAnchor.constraint(equalToConstant: 44),
            recordCancelButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        // 会话内搜索栏（默认收起、高 0 不占位）：搜索框＋取消＋提示行。
        // 提示行明说只搜本机已有消息；结果表盖在聊天列表上方，输入条不动。
        // （容器已在权限横幅一段先入树，此处只搭子视图与约束。）
        searchFieldBox.translatesAutoresizingMaskIntoConstraints = false
        searchFieldBox.backgroundColor = BearyColors.surface2
        searchFieldBox.layer.cornerRadius = 18
        searchFieldBox.clipsToBounds = true
        searchContainer.addSubview(searchFieldBox)
        let searchIconView = UIImageView()
        searchIconView.translatesAutoresizingMaskIntoConstraints = false
        searchIconView.image = BearyIconImages.image(named: "icon_search", pointSize: 18)
        searchIconView.tintColor = BearyColors.gray
        searchIconView.contentMode = .scaleAspectFit
        searchFieldBox.addSubview(searchIconView)
        // 搜索框口径走共享工厂 BearySearchField（scaled 15、灰占位、return 键、delegate、敲键回调）。
        BearySearchField.configure(
            searchField,
            placeholder: NSLocalizedString("search.placeholder.chat_history", comment: ""),
            pointSize: 15,
            scaling: .scaled,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(searchFieldChanged)
        )
        searchField.accessibilityLabel = "搜索聊天记录"
        searchFieldBox.addSubview(searchField)
        searchCancelButton.translatesAutoresizingMaskIntoConstraints = false
        searchCancelButton.setTitle("取消", for: .normal)
        searchCancelButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        searchCancelButton.titleLabel?.adjustsFontForContentSizeCategory = true
        searchCancelButton.setTitleColor(BearyColors.ink, for: .normal)
        searchCancelButton.addTarget(self, action: #selector(searchCancelTapped), for: .touchUpInside)
        searchCancelButton.bearyAddPressFeedback()
        searchContainer.addSubview(searchCancelButton)
        searchHintLabel.translatesAutoresizingMaskIntoConstraints = false
        searchHintLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 12))
        searchHintLabel.adjustsFontForContentSizeCategory = true
        searchHintLabel.textColor = BearyColors.gray
        searchHintLabel.text = "仅搜索本设备已有的消息"
        searchContainer.addSubview(searchHintLabel)
        searchContainerHeight = searchContainer.heightAnchor.constraint(equalToConstant: 0)
        searchContainerHeight?.isActive = true
        NSLayoutConstraint.activate([
            searchContainer.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            searchContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            searchFieldBox.topAnchor.constraint(equalTo: searchContainer.topAnchor, constant: 8),
            searchFieldBox.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            searchFieldBox.trailingAnchor.constraint(equalTo: searchCancelButton.leadingAnchor, constant: -8),
            searchFieldBox.heightAnchor.constraint(equalToConstant: 36),
            searchIconView.leadingAnchor.constraint(equalTo: searchFieldBox.leadingAnchor, constant: 12),
            searchIconView.centerYAnchor.constraint(equalTo: searchFieldBox.centerYAnchor),
            searchIconView.widthAnchor.constraint(equalToConstant: 18),
            searchIconView.heightAnchor.constraint(equalToConstant: 18),
            searchField.leadingAnchor.constraint(equalTo: searchIconView.trailingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: searchFieldBox.trailingAnchor, constant: -12),
            searchField.topAnchor.constraint(equalTo: searchFieldBox.topAnchor),
            searchField.bottomAnchor.constraint(equalTo: searchFieldBox.bottomAnchor),
            searchCancelButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            searchCancelButton.centerYAnchor.constraint(equalTo: searchFieldBox.centerYAnchor),
            searchCancelButton.widthAnchor.constraint(equalToConstant: 44),
            searchCancelButton.heightAnchor.constraint(equalToConstant: 44),
            searchHintLabel.topAnchor.constraint(equalTo: searchFieldBox.bottomAnchor, constant: 6),
            searchHintLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            searchHintLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
        ])
        // 提示行底约束定容器展开时的高度（defaultHigh：收起时 0 高约束优先，
        // 它静默让位，不报约束冲突）；收起时只剩 0 高约束生效。
        let searchHintBottom = searchHintLabel.bottomAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: -8)
        searchHintBottom.priority = .defaultHigh
        searchHintBottom.isActive = true
        // 搜索结果表：与聊天列表同区，打开搜索时盖住聊天列表；无结果时显提示行。
        searchResultsTableView.translatesAutoresizingMaskIntoConstraints = false
        searchResultsTableView.backgroundColor = BearyColors.bg
        searchResultsTableView.separatorStyle = .singleLine
        searchResultsTableView.separatorColor = BearyColors.line
        searchResultsTableView.rowHeight = UITableView.automaticDimension
        searchResultsTableView.estimatedRowHeight = 64
        searchResultsTableView.delegate = self
        searchResultsTableView.dataSource = self
        searchResultsTableView.register(BearyDMChatSearchResultCell.self, forCellReuseIdentifier: "dmSearchResultCell")
        searchResultsTableView.isHidden = true
        view.addSubview(searchResultsTableView)
        searchEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        searchEmptyLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
        searchEmptyLabel.adjustsFontForContentSizeCategory = true
        searchEmptyLabel.textColor = BearyColors.gray
        searchEmptyLabel.textAlignment = .center
        searchEmptyLabel.text = "没有找到相关消息"
        searchEmptyLabel.isHidden = true
        view.addSubview(searchEmptyLabel)
        NSLayoutConstraint.activate([
            searchResultsTableView.topAnchor.constraint(equalTo: permBannerView.bottomAnchor),
            searchResultsTableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchResultsTableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            searchResultsTableView.bottomAnchor.constraint(equalTo: inputBar.topAnchor),
            searchEmptyLabel.centerXAnchor.constraint(equalTo: searchResultsTableView.centerXAnchor),
            searchEmptyLabel.centerYAnchor.constraint(equalTo: searchResultsTableView.centerYAnchor),
            searchEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            searchEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
        ])

        // 2026-11-04：键盘跟随改走 keyboardLayoutGuide，不再监听键盘通知。
        // 先显本地消息（服务端 7 天到期后本地仍可看），再拉服务端合并。
        if let userId = peer.id {
            // 第七轮④：本地读取回包也要凭页面身份——发起时捕获账号 + 代次，
            // 回包时正在为切号关闭、或账号/代次已变即丢弃，不把旧消息写回。
            let loadAccountId = storeAccountId
            let loadEpoch = identityGeneration
            // 读盘走后台串行队列，结果回主线程（与 loadLatest 的落盘同队列、保顺序）。
            BearyDMStore.messages(accountId: storeAccountId, peerId: userId) { [weak self] local in
                guard let self = self else { return }
                guard !self.isClosingForIdentityChange,
                      self.isRequestCurrent(accountId: loadAccountId, epoch: loadEpoch) else { return }
                self.showCorruptStoreToastIfNeeded()
                self.localMessagesLoaded = true
                guard !local.isEmpty else {
                    // 本地确实无消息：首屏加载态现在才断言——若最新页
                    // 请求在途（viewDidLoad 同步调的 loadLatest），按
                    // 原口径立起；请求没在途（未登录/被排队吞掉等）不立，
                    // 免得无请求在跑却一直转圈。
                    if self.latestLoading { self.showFirstLoadStateIfNeeded() }
                    return
                }
                // 只补尚无记录的服务端行；在途待发留在末尾不动。
                let existingIds = Set(self.messages.compactMap { $0.id })
                let missing = local.filter { m in !(m.id.map { existingIds.contains($0) } ?? false) }
                guard !missing.isEmpty else { return }
                // 审计 26-8：本地恢复不再无条件滚到底——复用 loadLatest 的口径，
                // 改表前先拍底部态与锚点（首个可见行 + 视口内偏移）；近底才跟随
                // 到底，离底时复位锚点、保留当前阅读位置，不打断正在读旧消息的用户。
                // 底部态须用改表前的值：reload 后新消息撑高表，再判会把在底部的
                // 用户误判为离底。空表 isNearBottom 恒真，首开仍到底。
                let wasNearBottomBeforeReload = self.isNearBottom()
                let restoreAnchorIndexPath = self.tableView.indexPathsForVisibleRows?.sorted().first
                let restoreAnchorMessageId = restoreAnchorIndexPath.flatMap { $0.row < self.messages.count ? self.messages[$0.row].id : nil }
                let restoreAnchorViewportOffset: CGFloat = {
                    guard let restoreAnchorIndexPath = restoreAnchorIndexPath else { return 0 }
                    let rect = self.tableView.rectForRow(at: restoreAnchorIndexPath)
                    return rect.origin.y - self.tableView.contentOffset.y
                }()
                let restoreOffsetY = self.tableView.contentOffset.y
                let restoreOldHeight = self.tableView.contentSize.height
                let temps = self.messages.filter { $0.localKey != nil }
                let server = (self.messages.filter { $0.localKey == nil } + missing).sorted { ($0.id ?? 0) < ($1.id ?? 0) }
                self.messages = server + temps
                // 审计 26-7：首批本地消息已上表即结束首屏加载态——
                // 否则加载视图先显、再被本地内容盖住，直至网络回包才收起；与网络回包同款收起。
                self.firstLoadPending = false
                self.tableView.reloadData()
                self.tableView.layoutIfNeeded()
                if wasNearBottomBeforeReload {
                    self.scrollToBottomIfNeeded()
                } else if let anchorId = restoreAnchorMessageId,
                          let anchorIndex = self.messages.firstIndex(where: { $0.id == anchorId }) {
                    // 读旧消息：改表前拍的锚点行复位，视口内容原地不动。
                    let rect = self.tableView.rectForRow(at: IndexPath(row: anchorIndex, section: 0))
                    self.tableView.contentOffset = CGPoint(x: 0, y: rect.origin.y - restoreAnchorViewportOffset)
                } else {
                    // 锚点行已不在新表里：按插入高度平移当刻视口，内容仍原地不动。
                    let delta = self.tableView.contentSize.height - restoreOldHeight
                    self.tableView.contentOffset = CGPoint(x: 0, y: restoreOffsetY + delta)
                }
                // 本地恢复里可能已有对方发来的消息：加号门控按最新消息尾串重算。
                self.updatePlusButtonVisibility(animated: false)
            }
            // 审计四轮增量 12：恢复上次未落盘的待发——按存储状态如实回显
            //（不自动重发；服务端已有该行时 loadLatest 认领即清掉）。
            BearyDMStore.loadPendings(accountId: storeAccountId, peerId: userId) { [weak self] pendings in
                guard let self = self, !pendings.isEmpty else { return }
                guard !self.isClosingForIdentityChange,
                      self.isRequestCurrent(accountId: loadAccountId, epoch: loadEpoch) else { return }
                let existingKeys = Set(self.messages.compactMap { $0.localKey })
                var restored: [BearyAPI.DMMessage] = []
                for p in pendings where !existingKeys.contains(p.localKey) {
                    // 私信发图：正文为空且无 key 的待发（上传中途被杀）凭落盘
                    // 字节恢复——盘上有图即回显本地图、可重传；盘上也没有
                    // （本修之前的旧待发）才跳过；有 key 的凭 key 直链显图。
                    if p.body.isEmpty && p.imageKey == nil && p.audioDuration == nil {
                        guard let data = BearyDMStore.pendingImageData(localKey: p.localKey),
                              let image = UIImage(data: data) else { continue }
                        self.pendingLocalImages[p.localKey] = image
                    }
                    // 私信语音：正文为空且无图、有秒数的待发是语音行——盘上有
                    // 音频即回显波形、可重传；盘上也没有（本修之前的旧待发）
                    // 才跳过；有 key 的凭 key 下载播放。
                    if p.body.isEmpty && p.imageKey == nil && p.audioDuration != nil {
                        guard let data = BearyDMStore.pendingAudioData(localKey: p.localKey) else { continue }
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beary_dm_pending_audio_\(p.localKey).m4a")
                        try? data.write(to: url, options: .atomic)
                        self.pendingLocalAudio[p.localKey] = url
                    }
                    restored.append(BearyAPI.DMMessage(id: nil, senderId: self.storeAccountId, fromMe: true, body: p.body, createdAt: p.createdAt, localKey: p.localKey, replyTo: p.replyTo, replyFromMe: p.replyFromMe, replySenderName: p.replySenderName, replyBody: p.replyBody, imageKey: p.imageKey, imageW: p.imageW, imageH: p.imageH, audioKey: p.audioKey, audioDuration: p.audioDuration))
                    // 第 17 轮：失败态如实恢复——明确失败的回失败集（保留 alert 重试入口），
                    // 发送中（结果未知）的降为未确认，未确认的保持未确认。
                    switch p.status {
                    case .failed:
                        self.failedSendKeys.insert(p.localKey)
                    case .sending, .unconfirmed:
                        self.unconfirmedSendKeys.insert(p.localKey)
                    }
                    self.fadedRowKeys.insert("msg-pending-\(p.localKey)")
                }
                guard !restored.isEmpty else { return }
                // 审计 26-8：同历史恢复——改表前先拍底部态与锚点，近底才跟随
                // 到底，离底时复位锚点、保留当前阅读位置。
                let wasNearBottomBeforeReload = self.isNearBottom()
                let restoreAnchorIndexPath = self.tableView.indexPathsForVisibleRows?.sorted().first
                let restoreAnchorMessageId = restoreAnchorIndexPath.flatMap { $0.row < self.messages.count ? self.messages[$0.row].id : nil }
                let restoreAnchorViewportOffset: CGFloat = {
                    guard let restoreAnchorIndexPath = restoreAnchorIndexPath else { return 0 }
                    let rect = self.tableView.rectForRow(at: restoreAnchorIndexPath)
                    return rect.origin.y - self.tableView.contentOffset.y
                }()
                self.messages += restored
                // 待发也是本地内容：已上表即结束首屏加载态，与上面
                // 本地历史恢复同口径，不等网络回包。
                self.firstLoadPending = false
                self.updateEmptyState()
                self.tableView.reloadData()
                self.tableView.layoutIfNeeded()
                if wasNearBottomBeforeReload {
                    self.scrollToBottomIfNeeded()
                } else if let anchorId = restoreAnchorMessageId,
                          let anchorIndex = self.messages.firstIndex(where: { $0.id == anchorId }) {
                    // 读旧消息：改表前拍的锚点行复位，视口内容原地不动。
                    let rect = self.tableView.rectForRow(at: IndexPath(row: anchorIndex, section: 0))
                    self.tableView.contentOffset = CGPoint(x: 0, y: rect.origin.y - restoreAnchorViewportOffset)
                }
                // 锚点行不在新表里（首个可见行是无 id 的待发行）时不另行平移：
                // 待发只拼在末尾，原有行位置不变，contentOffset 不动即保留锚点。
                self.updatePlusButtonVisibility(animated: false)
            }
        }
        // 新一轮 01：回前台刷新可见行的时间标签（相对时间分钟边界外，前台恢复即刷新）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleForegroundForRelativeTime), name: UIApplication.willEnterForegroundNotification, object: nil)
        // 账号变化即关页（见 handleUserChanged）：切号后本页身份失效，
        // 旧内容不得残留、旧回包不得写盘；deinit 已清观察者。
        NotificationCenter.default.addObserver(self, selector: #selector(handleUserChanged), name: .bearyUserDidChange, object: nil)
        loadLatest()
        checkDMPermission()
        checkFollowStateForPlusButton()
        ensureNetworkMonitor()
        startPolling()
    }

    deinit {
        relativeTimeTimer?.invalidate()
        pollTimer?.invalidate()
        networkMonitor?.cancel()
        olderAutoRetryWorkItem?.cancel()
        voiceRecordTimer?.invalidate()
        voicePlaybackTimer?.invalidate()
        voiceRecorder?.stop()
        voicePlayer?.stop()
        if let observer = voiceInterruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        NotificationCenter.default.removeObserver(self)
    }

    /// 审计四轮 01：本地库损坏时弹一次提示——原文件已保留备份，不再被覆盖；
    /// 恢复/丢弃入口在 BearyDMStore（restoreCorruptBackup/discardCorruptStore）。
    private func showCorruptStoreToastIfNeeded() {
        guard !didShowCorruptStoreToast, BearyDMStore.isStoreCorrupt(accountId: storeAccountId) else { return }
        didShowCorruptStoreToast = true
        BearyToast.show(in: view, message: "本地聊天记录读取失败，原始文件已保留备份")
    }

    // MARK: - 会话内本机搜索

    @objc private func searchButtonTapped() {
        setSearchVisible(true)
        searchField.becomeFirstResponder()
    }

    @objc private func searchCancelTapped() {
        searchField.text = nil
        searchResults = []
        searchResultsTableView.reloadData()
        setSearchVisible(false)
        searchField.resignFirstResponder()
    }

    private func setSearchVisible(_ visible: Bool) {
        if visible {
            // 搜记录时引用条让位：搜索结果表盖在聊天列表上方，输入条不动；
            // 回复态一并取消，免得引用条与搜索表叠在一起。
            setReplying(to: nil)
        }
        searchContainer.isHidden = !visible
        // 展开时 0 高约束停用、高度由搜索框＋提示行内容定；收起时 0 高约束生效。
        searchContainerHeight?.isActive = !visible
        searchResultsTableView.isHidden = !visible
        searchEmptyLabel.isHidden = true
        // 展示审计 G6-T2：搜索提示只在无结果时出现（见 searchFieldChanged），
        // 开／关搜索栏时先藏起。
        searchHintLabel.isHidden = true
        if !visible {
            // 代次 +1：在途的搜索回包按代次丢弃，不回填已关掉的结果表。
            searchGeneration += 1
            searchResults = []
            searchResultsTableView.reloadData()
        }
        UIView.animate(withDuration: BearyMotion.normal) { self.view.layoutIfNeeded() }
    }

    @objc private func searchFieldChanged() {
        searchGeneration += 1
        let generation = searchGeneration
        let query = searchField.text ?? ""
        guard let peerId = peer.id else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            searchEmptyLabel.isHidden = true
            searchHintLabel.isHidden = true
            searchResultsTableView.reloadData()
            return
        }
        BearyDMStore.searchMessages(accountId: storeAccountId, peerId: peerId, query: trimmed) { [weak self] results in
            guard let self = self, generation == self.searchGeneration else { return }
            self.searchResults = results
            self.searchEmptyLabel.isHidden = !results.isEmpty
            // 提示只在无结果时与空态文案一起出现（G6-T2）。
            self.searchHintLabel.isHidden = !results.isEmpty
            self.searchResultsTableView.reloadData()
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    /// 点结果跳回原消息：已在当前页直接滚到该行；未加载出的旧消息先把本地
    /// 全量并回当前列表再滚，保留上下文（可继续上下翻）。
    private func jumpToSearchResult(_ message: BearyAPI.DMMessage) {
        setSearchVisible(false)
        searchField.resignFirstResponder()
        if let row = indexOfMessage(message) {
            scrollToMessageRow(row)
            return
        }
        guard let peerId = peer.id else { return }
        BearyDMStore.messages(accountId: storeAccountId, peerId: peerId) { [weak self] local in
            guard let self = self else { return }
            BearyDMStore.loadPendings(accountId: self.storeAccountId, peerId: peerId) { [weak self] pendings in
                guard let self = self else { return }
                var byId: [Int: BearyAPI.DMMessage] = [:]
                for m in self.messages where m.localKey == nil { if let id = m.id { byId[id] = m } }
                for m in local where m.localKey == nil { if let id = m.id { byId[id] = m } }
                let temps = self.messages.filter { $0.localKey != nil }
                let existingKeys = Set(temps.compactMap { $0.localKey })
                var restoredPendings: [BearyAPI.DMMessage] = []
                for p in pendings where !existingKeys.contains(p.localKey) {
                    // 私信发图：无 key 的图片待发凭落盘字节恢复本地图（同首屏
                    // 恢复口径）；盘上也没有（本修之前的旧待发）才跳过该行；
                    // 引用与图片字段一并带上，别只剩正文。
                    if p.body.isEmpty && p.imageKey == nil && p.audioDuration == nil {
                        guard let data = BearyDMStore.pendingImageData(localKey: p.localKey),
                              let image = UIImage(data: data) else { continue }
                        self.pendingLocalImages[p.localKey] = image
                    }
                    // 私信语音：同首屏恢复口径（见上）。
                    if p.body.isEmpty && p.imageKey == nil && p.audioDuration != nil {
                        guard let data = BearyDMStore.pendingAudioData(localKey: p.localKey) else { continue }
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beary_dm_pending_audio_\(p.localKey).m4a")
                        try? data.write(to: url, options: .atomic)
                        self.pendingLocalAudio[p.localKey] = url
                    }
                    restoredPendings.append(BearyAPI.DMMessage(id: nil, senderId: self.storeAccountId, fromMe: true, body: p.body, createdAt: p.createdAt, localKey: p.localKey, replyTo: p.replyTo, replyFromMe: p.replyFromMe, replySenderName: p.replySenderName, replyBody: p.replyBody, imageKey: p.imageKey, imageW: p.imageW, imageH: p.imageH, audioKey: p.audioKey, audioDuration: p.audioDuration))
                }
                self.messages = byId.values.sorted { ($0.id ?? 0) < ($1.id ?? 0) } + temps + restoredPendings
                self.tableView.reloadData()
                if let row = self.indexOfMessage(message) {
                    self.scrollToMessageRow(row)
                }
            }
        }
    }

    private func indexOfMessage(_ message: BearyAPI.DMMessage) -> Int? {
        if let id = message.id {
            return messages.firstIndex { $0.id == id }
        }
        if let key = message.localKey {
            return messages.firstIndex { $0.localKey == key }
        }
        return nil
    }

    private func scrollToMessageRow(_ row: Int) {
        guard row < messages.count else { return }
        tableView.layoutIfNeeded()
        let path = IndexPath(row: row, section: 0)
        tableView.scrollToRow(at: path, at: .middle, animated: true)
        // 命中行短暂高亮：入场淡入（willDisplay）走完后再闪一次底色，位置即上下文。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, let cell = self.tableView.cellForRow(at: path) else { return }
            UIView.animate(withDuration: 0.3, animations: {
                cell.contentView.backgroundColor = BearyColors.surface2
            }, completion: { _ in
                UIView.animate(withDuration: 0.6) {
                    cell.contentView.backgroundColor = BearyColors.bg
                }
            })
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startRelativeTimeTimer()
        startPolling()
        refreshVisibleTimeLabels()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopRelativeTimeTimer()
        stopPolling()
        stopVoicePlayback()
        discardVoiceRecording()
    }

    /// 新一轮 01：相对时间只由页面统一刷新——首拍对齐下一分钟边界，之后每 60 秒
    /// 一拍（自调度，计时漂移自动纠回边界）。不要每个 Cell 各开一个 Timer。
    private func startRelativeTimeTimer() {
        relativeTimeTimer?.invalidate()
        let delay = 60.0 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60.0)
        relativeTimeTimer = Timer.scheduledTimer(withTimeInterval: max(delay, 1.0), repeats: false) { [weak self] _ in
            self?.refreshVisibleTimeLabels()
            self?.startRelativeTimeTimer()
        }
    }

    private func stopRelativeTimeTimer() {
        relativeTimeTimer?.invalidate()
        relativeTimeTimer = nil
    }

    /// 当前轮询间隔：无失败 60 秒；连续失败 1 次 120 秒、≥2 次 300 秒封顶。
    private var pollInterval: TimeInterval {
        switch pollFailureCount {
        case 0: return 60
        case 1: return 120
        default: return 300
        }
    }

    /// 弱网监听：首报前默认有网（不拦首拉）；断网即停轮询（在途请求由原有
    /// 回包路径收尾），恢复后若页面仍可见立即重拉一次并重开轮询。
    /// monitor 只在页面存续期间跑，deinit 取消。
    private func ensureNetworkMonitor() {
        guard networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let wasSatisfied = self.isNetworkSatisfied
                self.isNetworkSatisfied = path.status == .satisfied
                if !wasSatisfied && self.isNetworkSatisfied {
                    guard self.view.window != nil && !self.view.isHidden else { return }
                    self.startPolling()
                    self.loadLatest()
                } else if wasSatisfied && !self.isNetworkSatisfied {
                    self.stopPolling()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.beary.dm-chat.network"))
        networkMonitor = monitor
    }

    /// 60 秒轮询（通知页 startPolling 同款）：无失败时首拍对齐下一分钟边界，
    /// 之后每 60 秒一拍（自调度，计时漂移自动纠回边界）；每拍走 loadLatest()，
    /// 在途时由 loadLatest 内部的 refreshQueued 排队补跑，不丢刷新。
    /// 退避中（pollFailureCount > 0）不再对齐分钟边界，直接按退避间隔排下一拍；
    /// 弱网时不排 timer，等网络恢复回调再重开（见 ensureNetworkMonitor）。
    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard isNetworkSatisfied else { return }
        let delay: TimeInterval
        if pollFailureCount == 0 {
            delay = 60.0 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60.0)
        } else {
            delay = pollInterval
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: max(delay, 1.0), repeats: false) { [weak self] _ in
            self?.startPolling()
            guard let strongSelf = self, strongSelf.view.window != nil && !strongSelf.view.isHidden,
                  strongSelf.isNetworkSatisfied else { return }
            strongSelf.loadLatest()
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// 新一轮 01：只更新可见行的时间 Label（滚动位置、入场动效均不动），不 reloadData。
    private func refreshVisibleTimeLabels() {
        guard view.window != nil && !view.isHidden else { return }
        for cell in tableView.visibleCells {
            (cell as? BearyDMMessageCell)?.refreshTimeLabel()
        }
    }

    @objc private func handleForegroundForRelativeTime() {
        refreshVisibleTimeLabels()
        startRelativeTimeTimer()
        // 回前台即拉一次最新消息（通知页回前台轻量刷新同款）：不用等下一拍。
        startPolling()
        loadLatest()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 审计复核结论：旧写法无条件触发。DM 全屏 modal 上再盖登录门时
        //（发送 401 → onRequireLogin → presentLoginGate）也会走 viewDidDisappear，
        // 旧写法会在仍在会话内时误刷新会话列表/通知。故只在真正 dismiss/出栈时触发。
        if isBeingDismissed || isMovingFromParent || presentingViewController == nil {
            // modal dismiss 后容器刷新会话列表未读与通知未读（本页不直接碰别页模型）。
            onClosed?()
        }
    }

    @objc private func closeTapped() {
        onBack?()
    }

    @objc private func messageAreaTapped() {
        view.endEditing(true)
    }

    /// 请求回包身份校验（发起时捕获账号 + 代次，回包时任一不匹配即丢弃）：
    /// 切号夹在请求与回包之间时，旧号回包绝不碰界面、不写盘、不触发后续拉取。
    private func isRequestCurrent(accountId: Int?, epoch: Int) -> Bool {
        accountId == SessionManager.shared.currentUser?.id
            && accountId == storeAccountId
            && epoch == BearyAPI.shared.authEpoch
    }

    /// 入口守卫：账号已变即关页（返回 false，调用方直接 return）；
    /// 同号仅代次变了（重登/取消恢复）则续绑代次后放行；
    /// 未登录由各入口原有的 onRequireLogin 路径处理，本处不拦、不关页。
    @discardableResult
    private func ensureIdentityCurrent() -> Bool {
        guard SessionManager.shared.isLoggedIn else { return false }
        guard SessionManager.shared.currentUser?.id == storeAccountId else {
            closeForIdentityChange()
            return false
        }
        if BearyAPI.shared.authEpoch != identityGeneration {
            identityGeneration = BearyAPI.shared.authEpoch
        }
        return true
    }

    /// 切号关页：先清旧页面内容（表与失败态），再关页。登录弹层若正盖在
    /// 本页之上，先收弹层再关本页——直接调 onBack 会只关掉弹层而留下本页
    ///（dismiss 关的是被本页 present 出的页）。
    private func closeForIdentityChange() {
        guard !isClosingForIdentityChange else { return }
        isClosingForIdentityChange = true
        messages = []
        failedSendKeys = []
        tableView.reloadData()
        if presentedViewController != nil {
            presentedViewController?.dismiss(animated: false) { [weak self] in self?.onBack?() }
        } else {
            onBack?()
        }
    }

    /// 审计第 26 项第 1 项：会话失效时只遮内容，不关页、不清表。
    /// 当前无账号即显示遮罩；同号在时撤掉（重登同号时广播会再走这里）；
    /// 切号不碰遮罩，关页逻辑接管。
    private func updateSessionMask() {
        let sessionInvalid = SessionManager.shared.currentUser == nil
        sessionMaskView.isHidden = !sessionInvalid
        tableView.accessibilityElementsHidden = sessionInvalid
        inputBar.accessibilityElementsHidden = sessionInvalid
    }

    /// 账号变化广播：切到另一账号即清旧内容关页；同号重登/取消恢复只续绑
    /// 代次（本页仍是该账号的页，在途旧回包凭请求时捕获的代次丢弃），
    /// 并撤掉会话失效遮罩恢复显示；
    /// 退出/过期（当前无账号）不关页——只显示遮罩盖住已加载的私信，
    /// 下次动作走原有登录门，重登同号仍留本页，重登他号再由此关页。
    @objc private func handleUserChanged() {
        guard let currentId = SessionManager.shared.currentUser?.id else {
            updateSessionMask()
            return
        }
        guard currentId == storeAccountId else {
            closeForIdentityChange()
            return
        }
        if BearyAPI.shared.authEpoch != identityGeneration {
            identityGeneration = BearyAPI.shared.authEpoch
        }
        updateSessionMask()
    }

    func textViewDidChange(_ textView: UITextView) {
        // 第七轮②：用户输入变化即推高版本，落盘回调凭此判断输入框里的
        // 内容是否仍属于本次发送（程序设值不走 delegate，不推版本）。
        inputVersion += 1
        updateSendButton()
        updateInputChrome()
        updateInputTextViewHeight()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // iPad 600 居中列（M11）：仅 iPad 且宽 ≥821 用 600 居中，其余用全宽；
        // 切换时重算一次（PlusBenefits 同款口径）。
        let wantWide = BearyDesktop.isWide(view.bounds.width)
        if wantWide != contentIsWide {
            contentIsWide = wantWide
            tableViewNarrowLeading?.isActive = !wantWide
            tableViewNarrowTrailing?.isActive = !wantWide
            tableViewWideWidth?.isActive = wantWide
            tableViewWideCenterX?.isActive = wantWide
            inputBarNarrowLeading?.isActive = !wantWide
            inputBarNarrowTrailing?.isActive = !wantWide
            inputBarWideWidth?.isActive = wantWide
            inputBarWideCenterX?.isActive = wantWide
        }
        if tableView.bounds.width > 0 && pullView.frame.width != tableView.bounds.width {
            pullView.frame.size.width = tableView.bounds.width
        }
        updateInputTextViewHeight()
        updateInputBoxCapsule()
        updateBottomPinSpacer()
        updateNewMessagePillLayout()
    }

    /// 输入框高度跟内容走：空态一行，随输入长高，到五行封顶后框内滚动（isScrollEnabled 已开）。
    /// 用 sizeThatFits 量内容高、按当前字号算一/五行上下限；只在变化时改约束，避免布局往复。
    /// 行数变化时高度改动走 0.18s 布局动画（BearyMotion.localStateDuration，局部状态档）：
    /// 在底部时 contentOffset 同量跟进、末条消息钉在原地；读旧消息时不碰 offset、
    /// 列表顶边不动、阅读位置自然保留。键盘仍由 keyboardLayoutGuide 跟随，
    /// 本动画只动输入栏高度，不与键盘动画争抢。
    private func updateInputTextViewHeight() {
        let width = inputTextView.bounds.width
        guard width > 0 else { return }
        updateInputBarMultilineMode()
        let font = inputTextView.font ?? UIFont.systemFont(ofSize: 15)
        let insets = inputTextView.textContainerInset.top + inputTextView.textContainerInset.bottom
        let minHeight = max(36, font.lineHeight + insets)
        let maxHeight = font.lineHeight * 5 + insets
        let fitting = inputTextView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(fitting, minHeight), maxHeight)
        guard let constraint = inputTextViewHeightConstraint, constraint.constant != height else { return }
        // 同字号同宽下 sizeThatFits 按行高阶梯变，高度变化即行数变化。
        let delta = height - constraint.constant
        constraint.constant = height
        let atBottom = isNearBottom()
        guard BearyMotion.animated(true) else {
            view.layoutIfNeeded()
            if atBottom { scrollToBottomIfNeeded() }
            return
        }
        UIView.animate(withDuration: BearyMotion.localStateDuration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
            self.view.layoutIfNeeded()
            if atBottom {
                // 输入栏长高、列表底边上移时，把 offset 同量下移，末条消息钉在原地；
                // 输入栏缩回时反向。夹在合法偏移区间内，不越界。
                let top = -self.tableView.adjustedContentInset.top
                let bottom = max(top, self.tableView.contentSize.height - self.tableView.bounds.height + self.tableView.adjustedContentInset.bottom)
                self.tableView.contentOffset.y = min(max(self.tableView.contentOffset.y + delta, top), bottom)
            }
            // 不在底部时不碰 contentOffset：列表顶边不动，阅读位置自然保留。
        }, completion: nil)
    }

    /// 输入框真胶囊：圆角 = 盒子当前高度的一半。盒子高随输入多行／引用条
    /// 展开变化，每次布局后重算（与 updateInputTextViewHeight 同一处，
    /// 不另开回调）；描边 overlay 同圆角。单行高 36 → 半径 18，
    /// 正好是预览 v11 胶囊的半圆。
    private func updateInputBoxCapsule() {
        guard inputBoxView.bounds.height > 0 else { return }
        let radius = inputBoxView.bounds.height / 2
        inputBoxView.layer.cornerRadius = radius
        inputBoxBorderView.layer.cornerRadius = radius
    }

    /// 多行模式切换（预览 v11 长文多行）：窄宽下超过一行即输入框占满整行在上、
    /// 发送钮沉到底部一行；删回一行即恢复并排。行数按窄宽（发送钮在侧时）量，
    /// 与当前模式无关，切换不往复；只在变化时改约束。
    private func updateInputBarMultilineMode() {
        let barWidth = inputBar.bounds.width
        // 发送钮定宽 60（与约束段最小宽一致）：不再读 sendButton.bounds.width，
        // 该宽度此前已被错分（实测 240pt），读它等于自我印证。
        let buttonWidth: CGFloat = 60
        guard barWidth > 0, buttonWidth > 0, let font = inputTextView.font else { return }
        // 窄宽＝栏宽 − 安全区 − 输入框左距（加号显示时 48、隐藏时 16）
        // − 间隙 8 − 发送钮 − 右 16。
        let leadingInset: CGFloat = plusButtonShown ? (Self.plusButtonLeading + Self.plusButtonSide + Self.plusButtonGap) : Self.inputBoxLeadingHidden
        let narrowWidth = barWidth - view.safeAreaInsets.left - view.safeAreaInsets.right - leadingInset - 8 - buttonWidth - 16
        guard narrowWidth > 0 else { return }
        let insets = inputTextView.textContainerInset.top + inputTextView.textContainerInset.bottom
        let minHeight = max(36, font.lineHeight + insets)
        let fitting = inputTextView.sizeThatFits(CGSize(width: narrowWidth, height: .greatestFiniteMagnitude)).height
        let multiline = fitting > minHeight
        guard multiline != isInputBarMultiline else { return }
        isInputBarMultiline = multiline
        inputBoxTrailingNarrowConstraint?.isActive = !multiline
        inputBoxTrailingWideConstraint?.isActive = multiline
        sendButtonTopConstraint?.isActive = multiline
        updateCountConstraints()
    }

    /// 输入框占位与接近 2000 字计数（审计）：占位随有无文字显隐；
    /// 计数仅在 ≥1800 字时出现；发送时超限仍 toast。
    /// 计数单位与服务端一致：服务端 dm/send 按 JS .length（UTF-16 码元）判 2000
    /// 上限（worker.js:9168），故此处与发送守卫同走 utf16.count；Swift .count
    /// （字素簇）会在表情多的消息上少算、致客户端放行而服务端 400。
    private func updateInputChrome() {
        placeholderLabel.isHidden = !inputTextView.text.isEmpty
        // 服务端先 trim 再判长，显示计数同样按 trim 后算（首尾空白不占数）。
        let count = inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        countLabel.isHidden = count < 1800
        countLabel.text = Self.messageLimit.countText(for: count)
        // 展示审计 G6-H9：计数在输入条内显隐，发送钮左缘随之切——计数显时
        // 输入框→计数→发送钮，计数藏时输入框直连发送钮；pill 不再随计数上移。
        updateCountConstraints()
        updateNewMessagePillLayout()
    }

    /// G6-H9 计数约束开关（变基适配多行模式）：三段链只在单行态生效——多行态发送钮沉到
    /// 盒子下方、盒子宽链已定发送钮左缘，leading 约束再钉会与宽链打架（发送钮被推出右缘）；
    /// 多行态计数改由低优先级 fallback 钉在发送钮左侧（centerY 已与发送钮同中线）。
    /// 单行态下输入框→发送钮的直连由盒子宽链等价保证，textView 直连约束恒不激活。
    private func updateCountConstraints() {
        let count = inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        let showCount = count >= 1800
        let narrow = !isInputBarMultiline
        sendButtonLeadingToTextViewConstraint?.isActive = false
        sendButtonLeadingToCountConstraint?.isActive = showCount && narrow
        countLabelLeadingConstraint?.isActive = showCount && narrow
    }

    private func isNearBottom() -> Bool {
        guard !messages.isEmpty else { return true }
        let offsetY = tableView.contentOffset.y + tableView.bounds.height
        return offsetY >= tableView.contentSize.height - 80
    }

    @objc private func newMessagePillTapped() {
        setNewMessagePillVisible(false)
        scrollToBottomIfNeeded()
        // 点按 pill 即跳到底：最新消息已在眼前，标已读以当时最新对方消息 id 为准。
        markReadIfNeeded()
    }

    /// A6：新消息入口——只在用户读旧消息（不在底部）且回包带了新到的对方消息时出现；
    /// 文案带计数（"N 条新消息"），点按才跳到底；已在底部时不出现（直接接上）。
    private func showNewMessagePill(count: Int) {
        guard count > 0 else { return }
        pendingNewMessageCount = count
        newMessagePill.setTitle("\(count) 条新消息", for: .normal)
        setNewMessagePillVisible(true)
    }

    /// “新消息”pill 显隐唯一入口：显隐之外同步两件事——
    /// (1) 列表底部预留：pill 出现时 tableView.contentInset.bottom 预留 pill 所占高度
    /// （视觉高 32 + 与输入条的间距），底部一条消息不再被 pill 盖住；收起即清零。
    /// (2) 字数提示已收进输入条内（G6-H9），pill 恒贴输入条上方 -8，不再上移。
    /// 视觉高 32、圆角、颜色、字号一律不动；
    /// 操作区扩到 44 靠 BearyHit44Button 的 point(inside:)（视觉帧不动）。
    private func setNewMessagePillVisible(_ visible: Bool) {
        // A6：收起即消费——计数与文案一起清零，下次出现重新计数；
        // 显隐本身仍是唯一入口，调用点不动。
        if !visible {
            pendingNewMessageCount = 0
            if newMessagePill.title(for: .normal) != "新消息" {
                newMessagePill.setTitle("新消息", for: .normal)
            }
        }
        if newMessagePill.isHidden != !visible {
            newMessagePill.isHidden = !visible
        }
        updateNewMessagePillLayout()
    }

    private func updateNewMessagePillLayout() {
        let pillVisible = !newMessagePill.isHidden
        // 展示审计 G6-H9：计数已收进输入条，pill 恒贴输入条上方 -8，不再上移。
        let newConstant: CGFloat = -8
        if newMessagePillBottomConstraint?.constant != newConstant {
            newMessagePillBottomConstraint?.constant = newConstant
        }
        // 玻璃输入条（2026-11-30）：列表伸到条底，底部预留先垫条高、
        // 再加 pill 所占高度；未回提示行出现时同样预留其高度（行高＋与条的间距），
        // 末条消息不被提示行盖住。条高随输入框多行变化，刷新点见 viewDidLayoutSubviews。
        let hintReserved: CGFloat = unrepliedHintLabel.isHidden ? 0 : (unrepliedHintLabel.intrinsicContentSize.height + 8)
        let reserved: CGFloat = inputBar.bounds.height + (pillVisible ? (-newConstant + 32) : 0) + hintReserved
        if tableView.contentInset.bottom != reserved {
            tableView.contentInset.bottom = reserved
            tableView.scrollIndicatorInsets.bottom = reserved
        }
    }

    /// 翻旧加载态浮标：加载中转圈、失败显点按重试、平时隐藏。
    private func setOlderLoadingState(loading: Bool, failed: Bool) {
        olderLoadFailed = failed
        // 失败态才把重试命中扩到 44pt；加载中不扩，不多占列表触摸区。
        olderLoadingView.expandsHitArea = failed
        olderLoadingView.isHidden = !loading && !failed
        // 仅失败态暴露为可激活的重试按钮；加载中／平时读屏跳过，
        // 与可见文案同步（“加载失败，点按重试”）。
        olderLoadingView.isAccessibilityElement = failed
        olderLoadingView.accessibilityLabel = failed ? NSLocalizedString("common.load_failed", comment: "") : nil
        if loading {
            olderLoadingLabel.text = "正在加载更早消息…"
            olderLoadingSpinner.startAnimating()
        } else {
            olderLoadingSpinner.stopAnimating()
            if failed {
                olderLoadingLabel.text = NSLocalizedString("common.load_failed", comment: "")
            }
        }
    }

    @objc private func olderLoadingViewTapped() {
        // 仅失败态可点按重试；加载中点按无动作。
        guard olderLoadFailed, !olderLoading else { return }
        loadOlder()
    }

    private func updateSendButton() {
        let hasText = !inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // 第七轮①：清空输入框在落盘回调里才发生，「连点第二下因空文案
        // 被拦」的前提已不存在——落盘期间提交锁直接禁掉发送钮；锁只覆
        // 盖落盘阶段，确认后即放开，多条在途请求各自认领自己的待发行。
        sendButton.isEnabled = hasText && !sessionClosed && !dmNotAllowed && !isPersistingSend
        sendButton.alpha = sendButton.isEnabled ? 1 : 0.6
        updateMicButtonVisibility()
    }

    /// 麦克风／发送钮同槽互换（预览 syncSend）：没打字显麦克风、一打字变
    /// 发送钮；未回门控与加号同款（对方没回之前麦克风也不显示）。
    /// 输入框右距锚发送钮不变，互换不改布局、不跳动；会话关闭／档位不允许
    /// 时仍显禁用的发送钮（旧口径），麦克风不显示。
    private func updateMicButtonVisibility() {
        let hasText = !inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.isHidden = !hasText && !sessionClosed && !dmNotAllowed
        micButton.isHidden = hasText || !plusButtonShown || sessionClosed || dmNotAllowed
    }

    /// 短会话贴底：内容矮于表高时 scrollToRow 滚不动（offset 被夹在顶），
    /// 表从顶排、底部留空。表头垫一块间隔条把全表往下顶，末行落到输入栏上方。
    /// 注意不用表尾：plain 表未翻转，表尾在末行之下、只填空白，推不动行；
    /// 表头在首行之上，垫高即把行往下顶——同公式、改放表头才真顶起末行。
    /// 不用 contentInset.top 补偿——那是下拉刷新的地盘，会与
    /// begin/endCustomPullRefresh 抢同一字段。
    /// 补后 contentSize≈表高，isNearBottom 的算式仍成立（offset 0 即判到底）；
    /// 翻旧锚点按 rectForRow 算：短内容时前插行、表头同量缩，行位置不动；
    /// 内容长于表时表头为 0，锚点逻辑与原来完全一致。
    /// contentSize 含表头自身高度，算间隔先减掉它，否则两次调用会来回翻转。
    private func updateBottomPinSpacer() {
        tableView.layoutIfNeeded()
        let rowsHeight = tableView.contentSize.height - (tableView.tableHeaderView?.bounds.height ?? 0)
        let gap = tableView.bounds.height - rowsHeight - tableView.adjustedContentInset.bottom
        let height = messages.isEmpty ? 0 : max(0, gap)
        if let header = tableView.tableHeaderView, header.bounds.height == height {
            return
        }
        let spacer = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: height))
        spacer.backgroundColor = .clear
        tableView.tableHeaderView = spacer
    }

    private func scrollToBottomIfNeeded() {
        guard !messages.isEmpty else { return }
        tableView.layoutIfNeeded()
        updateBottomPinSpacer()
        let path = IndexPath(row: messages.count - 1, section: 0)
        tableView.scrollToRow(at: path, at: .bottom, animated: false)
    }

    /// 发送动画（2026-11-04 乐观发送入场）：末行是刚发出的本人消息且可见时，
    /// 让该 cell 从输入框位置动进它在历史区的位置。只走 transform（位移）
    /// + opacity，0.22s（与新行淡入口径同 dur），无弹簧无花哨；末行不是
    /// 本人消息（对方恰好同时发来）或不可见时不播。成功后本行不动——
    /// 点按即最终态，不二次闪动；服务端行认领时整行替换，不重播入场。
    private func animateLastMineRow() {
        guard let last = messages.last,
              last.senderId != nil,
              last.senderId == storeAccountId else { return }
        tableView.layoutIfNeeded()
        let path = IndexPath(row: messages.count - 1, section: 0)
        guard let cell = tableView.cellForRow(at: path) else { return }
        let cellCenterInView = tableView.convert(cell.center, to: view)
        let inputCenterInView = inputTextView.convert(
            CGPoint(x: inputTextView.bounds.midX, y: inputTextView.bounds.midY), to: view)
        let deltaY = inputCenterInView.y - cellCenterInView.y
        guard deltaY > 0 else { return }
        cell.alpha = 0
        cell.transform = CGAffineTransform(translationX: 0, y: deltaY)
        UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.normal : 0, delay: 0, options: .curveEaseOut, animations: {
            cell.alpha = 1
            cell.transform = .identity
        }, completion: nil)
    }

    /// 当前待发行（localKey 非空的行，即乐观落行后尚未被服务端行认领的）。
    private func pendingTemps() -> [BearyAPI.DMMessage] {
        messages.filter { $0.localKey != nil }
    }

    /// 认领窗口（审计四轮增量 05）：服务端时间须落在待发时间前后窗口内——
    /// 下限 5 秒容时钟偏差，上限 60 秒防晚到的同文案行被旧待发误认领。
    /// 窗口拦不住先失败、后成功同文场景（A 先失败、B 后成功时 A 仍在窗内），
    /// 该场景靠 reconcilePendingSends 排除失败行。审计第 26 轮第 5 项起，
    /// 带客户端 ID 的服务端行只走 ID 精确认领、不走本窗口（见 reconcilePendingSends）；
    /// 本窗口只作无 ID 旧消息的回退。
    private static let claimWindowBeforeMs = 5000
    private static let claimWindowAfterMs = 60000

    /// 待发行与服务端行配对认领：先按客户端消息 ID 精确配对——服务端行
    /// clientMessageId 等于待发 localKey 即认领（与正文、时间无关）；带 ID 的
    /// 服务端行只认自己的待发，不参与正文＋窗口回退（否则同文连发会串位）。
    /// 无 ID 的旧消息回退到原口径：服务端行须是本人、正文相同、服务端时间
    /// 落在待发时间前后窗口内（前 5 秒容时钟偏差、后 60 秒防晚到同文案行被
    /// 旧待发误认领）；一条服务端行只认领一条待发（同文案连发不串位）。
    /// 认领到的待发丢弃（服务端行已在列表里，不闪动、不重播）；未认领的待发
    /// 重新拼到末尾（失败态跟随 localKey 保留）。
    /// 审计第 17 轮第 6 项：失败行（failedSendKeys）不参与认领，留在末尾
    /// 保留失败态与重发入口；否则同文在 60s 窗内可误认领后一条成功发送
    /// 的服务端行（A 先失败、B 后成功时 A 会抢走 B 的行）。
    private func reconcilePendingSends(_ pending: [BearyAPI.DMMessage]) {
        guard !pending.isEmpty else { return }
        let myId = storeAccountId
        var usedServer = Set<Int>()
        var remaining: [BearyAPI.DMMessage] = []
        var claimedKeys: [String] = []
        for temp in pending {
            guard let key = temp.localKey else { continue }
            guard !failedSendKeys.contains(key) else {
                remaining.append(temp)
                continue
            }
            if let idx = messages.indices.first(where: { i in
                guard !usedServer.contains(i),
                      messages[i].localKey == nil,
                      messages[i].senderId == myId else { return false }
                // ID 精确认领：与正文、时间无关。
                if messages[i].clientMessageId == key { return true }
                // 无 ID 旧消息回退：带 ID 的服务端行只认自己的待发，不走正文＋窗口。
                guard messages[i].clientMessageId == nil,
                      messages[i].body == temp.body,
                      // 私信发图：空正文的图片待发只认同 key 的服务端行；
                      // 无 key 的图片待发（上传没成）绝不能凭空正文＋窗口
                      // 认领任意一张服务端图——旧写法里 temp.imageKey == nil
                      // 恒真，等于没校验 key，同窗内误认领会把待发连同落盘
                      // 记录一起清掉（修“再发一条后旧图没了”）。
                      temp.body?.isEmpty == false || (messages[i].imageKey == temp.imageKey && messages[i].audioKey == temp.audioKey),
                      (messages[i].createdAt ?? 0) >= (temp.createdAt ?? 0) - Self.claimWindowBeforeMs,
                      (messages[i].createdAt ?? 0) <= (temp.createdAt ?? 0) + Self.claimWindowAfterMs else { return false }
                return true
            }) {
                usedServer.insert(idx)
                failedSendKeys.remove(key)
                unconfirmedSendKeys.remove(key)
                claimedKeys.append(key)
                // 认领成功：本地图不再需要（服务端行凭 key 直链显图）。
                pendingLocalImages.removeValue(forKey: key)
                // 认领成功：本地音频不再需要（服务端行凭 key 下载播放）；
                // 待发录音临时文件与波形采样缓存一并清掉。
                if let audioURL = pendingLocalAudio.removeValue(forKey: key) {
                    try? FileManager.default.removeItem(at: audioURL)
                }
                voiceSamplesCache.removeValue(forKey: key)
                // 认领成功：服务端行继承待发的已播标记，免得 willDisplay 再淡入一次。
                if let serverId = messages[idx].id {
                    fadedRowKeys.insert("msg-\(serverId)")
                }
            } else {
                remaining.append(temp)
            }
        }
        messages += remaining
        // 认领到的待发已在服务端落袋，待发存储里同步清掉（重启后不再恢复）。
        let accountId = storeAccountId
        for claimed in claimedKeys {
            BearyDMStore.removePending(localKey: claimed, accountId: accountId) { saved in
                // 审计第 18 轮 #12：写盘失败补试一次；仍失败不打扰用户，下次拉取认领时再同步。
                if !saved { BearyDMStore.removePending(localKey: claimed, accountId: accountId) }
            }
        }
    }

    /// 待发行重发：失败 alert 点按入口。重发期先清失败态（alert 消失），
    /// 成功靠重拉认领；再失败则 alert 回来；超时/未知与 401/403 走撤行口径
    ///（见 removePendingSend），不给会重复发出的重试。
    /// 审计四轮增量 03：同一条消息在请求结束前只允许一次重发（retryingKeys
    /// 按 localKey 区分，连点只发一次；回调时清除在途状态）。
    private func retrySend(key: String) {
        guard let userId = peer.id,
              let temp = messages.first(where: { $0.localKey == key }),
              let body = temp.body,
              !sessionClosed, !dmNotAllowed,
              !retryingKeys.contains(key),
              SessionManager.shared.isLoggedIn else { return }
        guard ensureIdentityCurrent() else { return }
        // 私信语音重发：语音待发以空正文＋秒数标识，走语音重发（文本重发不动）。
        if temp.body?.isEmpty == true, temp.audioDuration != nil {
            retryVoiceSend(key: key, temp: temp)
            return
        }
        // 私信发图重发：图片待发以空正文标识，走图片重发（文本重发不动）。
        if temp.body?.isEmpty == true {
            retryImageSend(key: key, temp: temp)
            return
        }
        retryingKeys.insert(key)
        failedSendKeys.remove(key)
        // 第 18 轮⑨：重发锚定本次发送时间——认领窗口按待发 createdAt 算，
        // 沿用首次发送时间会让超 60 秒后重发的行认领不上、与服务端行双气泡。
        // 内存待发与落盘记录同步改成本次时间（重启恢复也按新时间认领）。
        let retryMs = Date.nowMs
        if let row = messages.firstIndex(where: { $0.localKey == key }) {
            messages[row].createdAt = retryMs
        }
        BearyDMStore.updatePendingCreatedAt(localKey: key, createdAt: retryMs, accountId: storeAccountId)
        reloadPendingRow(key: key)
        // 本地优先：重发改了待发时间，通知消息页会话列表刷新本地行。
        NotificationCenter.default.post(name: .bearyDMMessageSent, object: nil)
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        // 审计第 26 轮第 5 项：重发沿用首次发送的 localKey 作客户端消息 ID，
        // 不生成新 ID——服务端认同一条消息。
        // 左滑回复：重发沿用首次发送的 replyTo（待发行自带引用字段），否则引用会丢。
        BearyAPI.shared.sendDM(userId: userId, body: body, clientMessageId: key, replyTo: temp.replyTo) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.retryingKeys.remove(key)
                // 切号夹在发送与回包之间时旧回包直接丢弃：不撤行、不 toast、
                // 不重拉（关页由账号变化广播负责）。
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                switch result {
                case .success:
                    // 审计第 17 轮第 5 项：成功不立即清待发，待 loadLatest
                    // 回包落盘后由 reconcilePendingSends 认领清理（同首发）。
                    self.dmNotAllowed = false
                    self.updatePermBanner()
                    self.loadLatest()
                case .failure(let error):
                    if case .unauthorized = error {
                        self.removePendingSend(key: key, restoreDraft: true)
                        self.onRequireLogin?()
                    } else if error.isDMNotAllowed {
                        self.removePendingSend(key: key, restoreDraft: true)
                        self.dmNotAllowed = true
                        self.updatePermBanner()
                    } else if error.isPermissionDenied {
                        self.removePendingSend(key: key, restoreDraft: true)
                        self.sessionClosed = true
                        self.inputTextView.isEditable = false
                        self.updateSendButton()
                        self.updateEmptyState()
                    } else if error.isTimeoutOrUnknownResult {
                        self.removePendingSend(key: key, restoreDraft: true)
                        BearyToast.show(in: self.view, message: "发送结果未知，请确认对方是否已收到后再重发")
                    } else {
                        // M3：确认未送达的失败只让这一条摇头并提示「没发出去」，其余行不动。
                        self.failedSendKeys.insert(key)
                        let accountId = self.storeAccountId
                        BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) { saved in
                            // 审计第 18 轮 #12：写盘失败补试一次；仍失败不打扰用户，内存态已是失败态。
                            if !saved { BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) }
                        }
                        self.reloadPendingRow(key: key)
                        DispatchQueue.main.async { [weak self] in self?.shakeFailedRow(key: key) }
                        BearyToast.show(in: self.view, message: "没发出去")
                    }
                }
            }
        }
    }

    /// 撤掉一条待发行（401/403/超时未知口径）：行留在记录里、记为未确认态
    /// （无重发入口，免得重复发出；时间旁画时钟图标，长按可复制正文核对）；
    /// 正文能回填输入框时回填（用户已打新字时不覆盖，记录仍留在会话里）。
    private func removePendingSend(key: String, restoreDraft: Bool) {
        guard let message = messages.first(where: { $0.localKey == key }) else { return }
        let body = message.body ?? ""
        unconfirmedSendKeys.insert(key)
        failedSendKeys.remove(key)
        // 审计四轮增量 12：待发存储里同步记为未确认（重启后恢复查看、只看不自动重发）。
        let accountId = storeAccountId
        BearyDMStore.updatePendingStatus(localKey: key, status: .unconfirmed, accountId: accountId) { saved in
            // 审计第 18 轮 #12：写盘失败补试一次；仍失败不打扰用户，内存态已是未确认态。
            if !saved { BearyDMStore.updatePendingStatus(localKey: key, status: .unconfirmed, accountId: accountId) }
        }
        if restoreDraft, !body.isEmpty {
            if inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                inputTextView.text = body
                updateSendButton()
                updateInputChrome()
                updateInputTextViewHeight()
            } else {
                BearyToast.show(in: view, message: NSLocalizedString("dm.sync.unconfirmed", comment: ""))
            }
        }
        updateEmptyState()
        tableView.reloadData()
    }

    /// 仅刷新一条待发行（失败态显隐切换），行已不在时不做事。
    private func reloadPendingRow(key: String) {
        guard let row = messages.firstIndex(where: { $0.localKey == key }) else { return }
        tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
    }

    /// M3：确认未送达的失败只让这一条摇头（标准拒绝动效 values [0,-8,8,-5,5,0]/0.38s，
    /// 与 BearyEditProfileViewController.playDenyShake 同口径；减动效时只跳视觉抖动），
    /// 其余行不动。reloadRows 后下一 runloop 再取 cell，取到的是刷新后的新 cell。
    private func shakeFailedRow(key: String) {
        guard let row = messages.firstIndex(where: { $0.localKey == key }) else { return }
        let indexPath = IndexPath(row: row, section: 0)
        tableView.layoutIfNeeded()
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        guard BearyMotion.animated(true) else { return }
        cell.layer.removeAnimation(forKey: "bearyDMFailShake")
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -8, 8, -5, 5, 0]
        shake.keyTimes = [0, 0.2, 0.4, 0.6, 0.8, 1]
        shake.duration = BearyMotion.screen
        cell.layer.add(shake, forKey: "bearyDMFailShake")
    }

    private func updateEmptyState() {
        // 首载骨架行在屏时不下空／失败结论（骨架行即加载态），
        // 空态只在首拉落定后才按 messages 判定（会话列表同款）。
        if showingSkeleton {
            emptyLabel.isHidden = true
            emptyStateView.isHidden = true
            loadFailedStateView.isHidden = true
            return
        }
        if sessionClosed {
            emptyLabel.text = "该会话已关闭"
            emptyLabel.isHidden = false
            emptyStateView.isHidden = true
            loadFailedStateView.isHidden = true
        } else if loadFailed && messages.isEmpty {
            // U5：失败态不再纯文字——StateView 带“重试”动作入口（点按重拉历史，不重发）。
            emptyLabel.isHidden = true
            emptyStateView.isHidden = true
            loadFailedStateView.configure(kind: .error, title: "加载失败", subtitle: nil, iconName: nil, actionTitle: "重试", onAction: { [weak self] in self?.loadLatest() })
            loadFailedStateView.isHidden = false
        } else if messages.isEmpty && BearyDMStore.isStoreCorrupt(accountId: storeAccountId) {
            // 第十轮 V-Data：空态判断在主线程，只读 ioQueue 已登记的损坏态，
            // 不再同步读盘。登记由进页本地加载（messages，经 cachedAll）与
            // 回包损坏检查（异步版 isCorrupt）触发；落定回调会再调一次
            // updateEmptyState，登记到时即纠正为空态。
            // 本地缓存损坏：不呈“还没有消息”空态；旧消息已保留在原文件与备份里，
            // 未被覆盖。重试只重拉服务端历史，损坏期间 saveMessages 拒绝回写。
            emptyLabel.isHidden = true
            emptyStateView.isHidden = true
            loadFailedStateView.configure(kind: .error, title: "本地消息损坏", subtitle: nil, iconName: nil, actionTitle: "重试", onAction: { [weak self] in self?.loadLatest() })
            loadFailedStateView.isHidden = false
        } else if messages.isEmpty {
            emptyLabel.isHidden = true
            emptyStateView.configure(kind: .empty, title: "还没有消息", subtitle: "发第一条纯文字消息吧", iconName: nil, actionTitle: nil)
            emptyStateView.isHidden = false
            loadFailedStateView.isHidden = true
        } else {
            emptyLabel.isHidden = true
            emptyStateView.isHidden = true
            loadFailedStateView.isHidden = true
        }
    }

    /// 标已读唯一入口：只在用户实际看到最新消息时调（回包当刻已到底部、
    /// 点按 pill 跳到底、手动滚到底）；读旧消息时不调，未读一直留到用户
    /// 真正看到最新对方消息。标哪条以调用时最新对方消息 id 为准。
    private func markReadIfNeeded() {
        guard let userId = peer.id, !didMarkRead, !markReadInFlight else { return }
        guard ensureIdentityCurrent() else { return }
        // 审计：已读失败不再“本页永不重试”——失败时不置 didMarkRead，
        // 下次回到到底部时再试，并 toast 说明（重试入口即下拉刷新后回到到底部）。
        // 标哪条：调用时最新对方消息 id；成功才记，下次以此为准判断有无新消息。
        // 对方判定用本页账号（storeAccountId），不用当前登录账号——切号后
        // 当前账号已变，仍按旧号比对才会把新号的消息当成对方消息误标。
        let markId = messages.last(where: { $0.senderId != nil && $0.senderId != storeAccountId })?.id
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        markReadInFlight = true
        BearyAPI.shared.markDMRead(userId: userId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 请求已结束：在途复位（身份过期也复位，免旧回包把本页的下次标已读锁死）。
                self.markReadInFlight = false
                // 标已读回包同样校验身份：切号后的旧回包不得把已读态记到新号会话上。
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                switch result {
                case .success:
                    self.didMarkRead = true
                    self.lastMarkedReadMessageId = markId
                case .failure:
                    BearyToast.show(in: self.view, message: "已读状态同步失败，下拉刷新可重试")
                }
            }
        }
    }

    /// 私信权限横幅：可见 = dmNotAllowed；输入与发送钮同步禁用/恢复。
    private func updatePermBanner() {
        permBannerView.isHidden = !dmNotAllowed
        // 显示：定高收起约束停用、最小高 36 生效，横幅随换行文字增高；
        // 隐藏：最小高停用、定高 0 生效，横幅不占位。
        permBannerHeight?.isActive = !dmNotAllowed
        permBannerMinHeight?.isActive = dmNotAllowed
        inputTextView.isEditable = !dmNotAllowed && !sessionClosed
        updateSendButton()
    }

    /// 进页查一次 can：false 即横幅 + 禁用；查不到不挡路（历史/发送的 403 再定）。
    private func checkDMPermission() {
        guard let userId = peer.id, SessionManager.shared.isLoggedIn else { return }
        guard ensureIdentityCurrent() else { return }
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.fetchDMCan(userId: userId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                switch result {
                case .success(let can):
                    // 开发者模式速切（仅内存，只改发送门）：对方允许私信三态由开发者模式页定；
                    // 真发送仍按服务端档位校验，403 时原地失败回滚（见 sendTapped）。
                    self.dmNotAllowed = !(BearyDevPreviewState.dmCanOverride ?? can.allowed ?? false)
                    self.updatePermBanner()
                case .failure:
                    break
                }
            }
        }
    }

    // MARK: - 私信发图（2026-11-29，人人可用，不走 Plus 门）

    /// 未回限制的加号显隐门控（本支自带实现，现行基底里未回限制是零命中）：
    /// 进页查一次互关态（失败不挡路，fail-open 显示加号）；对方回没回按
    /// 消息尾串实时判定——会话里有没有对方发来的消息。互关始终显示；
    /// 非互关时对方没回之前隐藏，对方一回实时恢复。输入框无语音按钮，
    /// 故门控只管加号。显隐切换时输入框左距约束同步换挡、加号带出现／
    /// 消失动效（淡入＋轻微放大，减动效直切终态）；切换后重算输入框高度
    ///（窄宽变了，多行判定同步跟上）。
    private func checkFollowStateForPlusButton() {
        guard let userId = peer.id, SessionManager.shared.isLoggedIn else { return }
        guard ensureIdentityCurrent() else { return }
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.fetchFollowState(userId: userId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                if case .success(let state) = result {
                    self.isMutual = state.mutual
                    self.updatePlusButtonVisibility(animated: true)
                }
            }
        }
    }

    /// 加号显隐唯一入口：互关未知／互关／对方已回时显示；非互关且对方
    /// 未回时隐藏。无变化时不做事（不重复播动效、不重复改约束）。
    private func updatePlusButtonVisibility(animated: Bool) {
        // 未回提示行与加号门控共用同一刷新点（消息尾串一变即重算，见 updateUnrepliedHint）。
        updateUnrepliedHint()
        let hasIncoming = messages.contains { $0.senderId != nil && $0.senderId != storeAccountId }
        let shouldShow = isMutual != false || hasIncoming
        guard shouldShow != plusButtonShown else { return }
        plusButtonShown = shouldShow
        inputBoxLeadingWithPlusConstraint?.isActive = shouldShow
        inputBoxLeadingNoPlusConstraint?.isActive = !shouldShow
        let animate = animated && BearyMotion.animated(true)
        if shouldShow {
            plusButton.isHidden = false
            plusButton.alpha = animate ? 0 : 1
            plusButton.transform = animate ? CGAffineTransform(scaleX: 0.6, y: 0.6) : .identity
            if animate {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: {
                    self.plusButton.alpha = 1
                    self.plusButton.transform = .identity
                    self.view.layoutIfNeeded()
                }, completion: nil)
            } else {
                view.layoutIfNeeded()
            }
        } else {
            if animate {
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.allowUserInteraction], animations: {
                    self.plusButton.alpha = 0
                    self.plusButton.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
                    self.view.layoutIfNeeded()
                }, completion: { _ in
                    self.plusButton.isHidden = true
                })
            } else {
                plusButton.isHidden = true
                view.layoutIfNeeded()
            }
        }
        updateMicButtonVisibility()
        updateInputTextViewHeight()
    }

    /// 未回己方条数（M19）：消息尾串里连续己方消息的条数；对方一回即归零。
    /// 待发行（无服务端 id）同样计入——已乐观上表、占着未回名额。
    /// 己方口径与本文件 cellForRow 一致（senderId == 本人 id）。
    private func unrepliedOwnCount() -> Int {
        var count = 0
        for message in messages.reversed() {
            guard message.senderId != nil && message.senderId == storeAccountId else { break }
            count += 1
        }
        return count
    }

    /// 未回提示行显隐（M19，2026-11-29 Li 定）：只在非互关且有未回己方消息时
    /// 显示（互关不受 3 条上限限制，不显示；对方一回、限制解除后消失）；
    /// 显隐翻转时同步刷新列表底部预留，末条消息不被提示行盖住。
    private func updateUnrepliedHint() {
        let shouldShow = isMutual == false && unrepliedOwnCount() > 0
        guard shouldShow != !unrepliedHintLabel.isHidden else { return }
        unrepliedHintLabel.isHidden = !shouldShow
        updateNewMessagePillLayout()
    }

    // MARK: - 私信语音录音（2026-12-02）

    /// 麦克风长按手势：按下即尝试录音（权限按需申请，见 startVoiceRecordingIfPermitted）；
    /// 手指上滑超阈值即待取消态，松手按待取消与否决定发送或作废。
    @objc private func voiceMicLongPressed(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard !sessionClosed, !dmNotAllowed else { return }
            guard SessionManager.shared.isLoggedIn else {
                onRequireLogin?()
                return
            }
            guard ensureIdentityCurrent() else { return }
            voicePressActive = true
            voiceCancelArmed = false
            voicePressStartY = gesture.location(in: view).y
            startVoiceRecordingIfPermitted()
        case .changed:
            guard voiceRecorder != nil else { return }
            let dy = gesture.location(in: view).y - voicePressStartY
            let armed = dy < -Self.voiceCancelSlideUp
            guard armed != voiceCancelArmed else { return }
            voiceCancelArmed = armed
            recordHintLabel.text = NSLocalizedString(armed ? "dm.voice.cancel_hint" : "dm.voice.recording_hint", comment: "")
            // H5：armed 提示字走 destructiveText（语义红 #E5484D 白底仅 3.91:1）。
            recordHintLabel.textColor = armed ? BearyColors.destructiveText : BearyColors.gray
        case .ended:
            voicePressActive = false
            guard voiceRecorder != nil else { return }
            if voiceCancelArmed {
                discardVoiceRecording()
            } else {
                finishVoiceRecording()
            }
        case .cancelled, .failed:
            voicePressActive = false
            discardVoiceRecording()
        default:
            break
        }
    }

    /// 录音权限：第一次按住麦克风时才申请；被拒给一句大白话提示，
    /// 不弹系统 alert 之外的东西（走 BearyToast）。
    private func startVoiceRecordingIfPermitted() {
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted:
            startVoiceRecording()
        case .denied:
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.mic_denied", comment: ""))
        case .undetermined:
            AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    guard granted else {
                        BearyToast.show(in: self.view, message: NSLocalizedString("dm.voice.mic_denied", comment: ""))
                        return
                    }
                    // 权限框里手指可能已松开：只在仍按住时才开始录。
                    guard self.voicePressActive else { return }
                    self.startVoiceRecording()
                }
            }
        @unknown default:
            break
        }
    }

    /// 开始录音：AAC/m4a 单声道 44.1kHz；录音时收键盘、输入框文字不动
    ///（录音只在空输入时能开始）；在播语音先停掉；首次录音 toast 一次提示。
    private func startVoiceRecording() {
        guard voiceRecorder == nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.mic_denied", comment: ""))
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beary_dm_voice_\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else {
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.mic_denied", comment: ""))
            return
        }
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.mic_denied", comment: ""))
            return
        }
        stopVoicePlayback()
        inputTextView.resignFirstResponder()
        voiceRecorder = recorder
        voiceRecordURL = url
        voiceRecordStartDate = Date()
        voiceLiveSamples = []
        voiceCancelArmed = false
        voiceRecordDotOn = true
        recordDotView.backgroundColor = BearyColors.red
        recordDotView.alpha = 1
        recordHintLabel.text = NSLocalizedString("dm.voice.recording_hint", comment: "")
        recordHintLabel.textColor = BearyColors.gray
        recordTimerLabel.text = "0:00"
        recordWaveformView.samples = []
        recordWaveformView.progress = 1
        inputBar.bringSubviewToFront(recordBar)
        recordBar.isHidden = false
        ensureVoiceInterruptionObserver()
        voiceRecordTimer?.invalidate()
        voiceRecordTimer = Timer.scheduledTimer(withTimeInterval: Self.voiceMeterInterval, repeats: true) { [weak self] _ in
            self?.voiceRecordTick()
        }
        if !UserDefaults.standard.bool(forKey: Self.voiceHintShownDefaultsKey) {
            UserDefaults.standard.set(true, forKey: Self.voiceHintShownDefaultsKey)
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.recording_hint", comment: ""))
        }
    }

    /// 录音计时（0.1s 一拍）：计时＋红点闪烁＋实时音量采样画波形；
    /// 60 秒到自动发送。
    private func voiceRecordTick() {
        guard let recorder = voiceRecorder, let start = voiceRecordStartDate else { return }
        let elapsed = Date().timeIntervalSince(start)
        recordTimerLabel.text = BearyVoiceSamples.durationText(seconds: Int(elapsed))
        voiceRecordDotOn.toggle()
        recordDotView.alpha = voiceRecordDotOn ? 1 : 0.35
        recorder.updateMeters()
        let level = BearyVoiceSamples.level(fromPower: recorder.averagePower(forChannel: 0))
        voiceLiveSamples.append(level)
        if voiceLiveSamples.count > Self.voiceWaveformBarCount * 4 {
            voiceLiveSamples.removeFirst(voiceLiveSamples.count - Self.voiceWaveformBarCount * 4)
        }
        recordWaveformView.samples = voiceLiveSamples
        if elapsed >= Self.voiceMaxSeconds {
            finishVoiceRecording()
        }
    }

    /// 松手发送：不足 1 秒作废＋toast；否则落盘待发、走上传＋发送链。
    private func finishVoiceRecording() {
        guard let recorder = voiceRecorder, let url = voiceRecordURL, let start = voiceRecordStartDate else {
            discardVoiceRecording()
            return
        }
        let elapsed = Date().timeIntervalSince(start)
        let samples = voiceLiveSamples
        recorder.stop()
        teardownVoiceRecording()
        guard elapsed >= Self.voiceMinSeconds else {
            try? FileManager.default.removeItem(at: url)
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.too_short", comment: ""))
            return
        }
        guard let data = try? Data(contentsOf: url) else { return }
        try? FileManager.default.removeItem(at: url)
        startVoiceSend(audioData: data, duration: Int(elapsed), samples: samples)
    }

    /// 作废录音：停录、删临时文件、收录音条（来电打断／× 取消／上滑取消同款）。
    /// 没录过音即无事可做（离页时也走这里，不动音频会话）。
    private func discardVoiceRecording() {
        guard voiceRecorder != nil || voiceRecordURL != nil else { return }
        if let recorder = voiceRecorder { recorder.stop() }
        if let url = voiceRecordURL { try? FileManager.default.removeItem(at: url) }
        teardownVoiceRecording()
    }

    private func teardownVoiceRecording() {
        voiceRecordTimer?.invalidate()
        voiceRecordTimer = nil
        voiceRecorder = nil
        voiceRecordURL = nil
        voiceRecordStartDate = nil
        voiceLiveSamples = []
        voiceCancelArmed = false
        recordBar.isHidden = true
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch { }
    }

    /// 录音条 × 取消：手指可能仍按着麦克风，顺手把按住旗也清掉，
    /// 免得权限回包晚到时又起一段新录音。
    @objc private func voiceRecordCancelTapped() {
        voicePressActive = false
        discardVoiceRecording()
    }

    // MARK: - 私信语音发送（2026-12-02）

    /// 语音发送：录音结束即乐观落行（本地音频即显波形），后台上传音频、
    /// 拿到 key 再调 dm/send 带 audio_key。录音文件落盘（见
    /// BearyDMStore.savePendingAudioData），失败／重启后凭盘上字节重传。
    /// 语音不带引用：录音时引用条被录音条盖住，语音本身不挂 reply_to，
    /// 录音前的回复态原样保留，录完仍可继续回那条。
    private func startVoiceSend(audioData: Data, duration: Int, samples: [CGFloat]) {
        guard let userId = peer.id, !sessionClosed, !dmNotAllowed else { return }
        guard SessionManager.shared.isLoggedIn else {
            onRequireLogin?()
            return
        }
        guard ensureIdentityCurrent() else { return }
        guard let myId = storeAccountId else {
            onRequireLogin?()
            return
        }
        let key = UUID().uuidString
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let temp = BearyAPI.DMMessage(id: nil, senderId: myId, fromMe: true, body: "", createdAt: nowMs, localKey: key, audioDuration: duration)
        let pending = BearyDMStore.PendingSend(localKey: key, peerId: userId, body: "", createdAt: nowMs, status: .sending, audioDuration: duration)
        let recordURL = FileManager.default.temporaryDirectory.appendingPathComponent("beary_dm_pending_audio_\(key).m4a")
        try? audioData.write(to: recordURL, options: .atomic)
        pendingLocalAudio[key] = recordURL
        voiceSamplesCache[key] = samples
        BearyDMStore.savePendingAudioData(localKey: key, data: audioData)
        let submitAccountId = storeAccountId
        let submitEpoch = BearyAPI.shared.authEpoch
        BearyDMStore.savePending(pending, accountId: storeAccountId) { [weak self] saved in
            guard let self = self else { return }
            guard saved else {
                self.pendingLocalAudio.removeValue(forKey: key)
                self.voiceSamplesCache.removeValue(forKey: key)
                BearyDMStore.removePendingAudioData(localKey: key)
                BearyToast.show(in: self.view, message: NSLocalizedString("dm.presend_save_failed", comment: ""))
                return
            }
            guard self.isRequestCurrent(accountId: submitAccountId, epoch: submitEpoch) else { return }
            self.messages.append(temp)
            // 本地优先：待发已落盘，通知消息页会话列表立刻刷新本地行（不走网络）。
            NotificationCenter.default.post(name: .bearyDMMessageSent, object: nil)
            self.fadedRowKeys.insert("msg-pending-\(key)")
            self.updateEmptyState()
            self.tableView.reloadData()
            self.scrollToBottomIfNeeded()
            self.animateLastMineRow()
            self.updateUnrepliedHint()
            self.uploadAudioForPending(key: key, audioData: audioData, duration: duration)
        }
    }

    /// 语音上传＋发送：上传拿 key 后先把 key 写回待发行与待发记录
    /// （重发／重启恢复凭它，不再重传），再调 dm/send。上传失败即
    /// 失败态（alert 点按重发）；发送回包口径与图片 sendImageMessage 同款。
    private func uploadAudioForPending(key: String, audioData: Data, duration: Int) {
        guard let userId = peer.id else { return }
        guard !voiceUploadingKeys.contains(key) else { return }
        voiceUploadingKeys.insert(key)
        let dataUrl = "data:audio/mp4;base64," + audioData.base64EncodedString()
        let requestAccountId = storeAccountId
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.uploadDMAudio(dataUrl: dataUrl, duration: duration) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.voiceUploadingKeys.remove(key)
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                switch result {
                case .success(let resp):
                    guard let audioKey = resp.key, !audioKey.isEmpty else {
                        self.markVoiceSendFailed(key: key)
                        return
                    }
                    if let row = self.messages.firstIndex(where: { $0.localKey == key }) {
                        self.messages[row].audioKey = audioKey
                    }
                    if let temp = self.messages.first(where: { $0.localKey == key }) {
                        let pending = BearyDMStore.PendingSend(localKey: key, peerId: userId, body: temp.body ?? "", createdAt: temp.createdAt ?? Int(Date().timeIntervalSince1970 * 1000), status: .sending, audioKey: audioKey, audioDuration: duration)
                        BearyDMStore.savePending(pending, accountId: self.storeAccountId)
                    }
                    self.reloadPendingRow(key: key)
                    self.sendVoiceMessage(key: key, userId: userId, audioKey: audioKey, duration: duration)
                case .failure(let error):
                    self.markVoiceSendFailed(key: key, quotaExceeded: error.isStorageQuotaExceeded)
                }
            }
        }
    }

    /// 语音消息发送：body 为空串，audio_key／秒数随请求带给服务端。
    private func sendVoiceMessage(key: String, userId: Int, audioKey: String, duration: Int) {
        let requestAccountId = storeAccountId
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.sendDM(userId: userId, body: "", clientMessageId: key, audioKey: audioKey, audioDuration: duration) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                self.handleVoiceSendResult(key: key, result: result)
            }
        }
    }

    /// 语音消息发送回包（与图片 handleImageSendResult 同款口径）：成功靠
    /// 重拉认领；401／档位 403／其他 403／超时走撤行，确认未送达走失败态。
    private func handleVoiceSendResult(key: String, result: Result<BearyAPI.FriendOkResponse, APIError>) {
        switch result {
        case .success:
            dmNotAllowed = false
            updatePermBanner()
            loadLatest()
        case .failure(let error):
            if case .unauthorized = error {
                removePendingSend(key: key, restoreDraft: true)
                onRequireLogin?()
            } else if error.isDMNotAllowed {
                removePendingSend(key: key, restoreDraft: true)
                dmNotAllowed = true
                updatePermBanner()
            } else if error.isPermissionDenied {
                removePendingSend(key: key, restoreDraft: true)
                sessionClosed = true
                inputTextView.isEditable = false
                updateSendButton()
                updateEmptyState()
            } else if error.isTimeoutOrUnknownResult {
                removePendingSend(key: key, restoreDraft: true)
                BearyToast.show(in: view, message: NSLocalizedString("dm.send.unknown_result", comment: ""))
            } else {
                markVoiceSendFailed(key: key)
            }
        }
    }

    /// 语音发送失败态（上传失败／确认未送达）：行留原地、侧边出 alert
    /// 图标点按重发（文本失败态同款），另 toast 一句。存储已满时 toast
    /// 改报满额原因（图片失败态同款）。
    private func markVoiceSendFailed(key: String, quotaExceeded: Bool = false) {
        failedSendKeys.insert(key)
        let accountId = storeAccountId
        BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) { saved in
            if !saved { BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) }
        }
        reloadPendingRow(key: key)
        DispatchQueue.main.async { [weak self] in self?.shakeFailedRow(key: key) }
        BearyToast.show(in: view, message: NSLocalizedString(quotaExceeded ? "server_error.storage_quota_exceeded" : "dm.voice.send_failed", comment: ""))
    }

    /// 语音待发重发（文本重发不动）：已有 key（上传已成、只发送失败）
    /// 直接重发消息；无 key 时凭落盘音频重走上传＋发送；落盘音频也不在
    ///（本修之前的旧待发）时撤行并明说——音频已不在本地，无法重传。
    private func retryVoiceSend(key: String, temp: BearyAPI.DMMessage) {
        guard let userId = peer.id,
              !sessionClosed, !dmNotAllowed,
              !retryingKeys.contains(key),
              SessionManager.shared.isLoggedIn else { return }
        guard ensureIdentityCurrent() else { return }
        retryingKeys.insert(key)
        failedSendKeys.remove(key)
        let retryMs = Int(Date().timeIntervalSince1970 * 1000)
        if let row = messages.firstIndex(where: { $0.localKey == key }) {
            messages[row].createdAt = retryMs
        }
        BearyDMStore.updatePendingCreatedAt(localKey: key, createdAt: retryMs, accountId: storeAccountId)
        reloadPendingRow(key: key)
        // 本地优先：重发改了待发时间，通知消息页会话列表刷新本地行。
        NotificationCenter.default.post(name: .bearyDMMessageSent, object: nil)
        let duration = temp.audioDuration ?? 0
        if let audioKey = temp.audioKey, !audioKey.isEmpty, duration > 0 {
            // 已有 key：只重发消息。alert 在 reloadPendingRow 后已藏起，
            // 在途不再能连点，故这里即清在途锁（与图片重发同款）。
            retryingKeys.remove(key)
            sendVoiceMessage(key: key, userId: userId, audioKey: audioKey, duration: duration)
            return
        }
        // 无 key：凭内存音频重走上传（落盘字节在即用它）。
        // 内存音频不在（重启后恢复的行）取落盘字节；两处都没有（本修之前的
        // 旧待发）才撤行明说。
        var audioData: Data?
        if let url = pendingLocalAudio[key], let data = try? Data(contentsOf: url) {
            audioData = data
        } else if let data = BearyDMStore.pendingAudioData(localKey: key) {
            audioData = data
        }
        guard let data = audioData, duration > 0 else {
            retryingKeys.remove(key)
            removePendingSend(key: key, restoreDraft: false)
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.audio_not_available", comment: ""))
            return
        }
        retryingKeys.remove(key)
        uploadAudioForPending(key: key, audioData: data, duration: duration)
    }

    // MARK: - 私信语音播放（2026-12-02）

    /// 在播消息键：待发行用 localKey、服务端行用 id（两者不会同时缺失）。
    private func voiceKey(for message: BearyAPI.DMMessage) -> String {
        if let key = message.localKey { return key }
        if let id = message.id { return "id-\(id)" }
        return "noid-\(message.createdAt ?? 0)"
    }

    /// 当前播放进度（0...1）：无在播播放器即 0。
    private func voicePlaybackProgress() -> CGFloat {
        guard let player = voicePlayer, player.duration > 0 else { return 0 }
        return CGFloat(max(0, min(1, player.currentTime / player.duration)))
    }

    /// 点按语音气泡播／停：同一时间只播一条；点在播那条即停。
    private func toggleVoicePlayback(for message: BearyAPI.DMMessage) {
        let key = voiceKey(for: message)
        if voicePlayingKey == key {
            stopVoicePlayback()
            return
        }
        stopVoicePlayback()
        // 待发行走本地音频（录音文件／落盘字节）。
        if let localKey = message.localKey, let url = pendingLocalAudio[localKey],
           let data = try? Data(contentsOf: url) {
            playVoiceData(data, key: key)
            return
        }
        if let localKey = message.localKey, let data = BearyDMStore.pendingAudioData(localKey: localKey) {
            playVoiceData(data, key: key)
            return
        }
        // 服务端行：磁盘缓存命中直接播，否则凭签名链接下载（24 小时有效）。
        if let audioKey = message.audioKey,
           let cacheURL = voiceAudioCacheURL(forKey: audioKey),
           let data = try? Data(contentsOf: cacheURL) {
            playVoiceData(data, key: key)
            return
        }
        guard let urlString = message.audioUrl, !urlString.isEmpty else { return }
        voicePlayingKey = key
        refreshVoicePlaybackCell()
        BearyAPI.shared.downloadDMAudio(urlString: urlString) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 下载期间切了条／离页即丢弃，不出声。
                guard self.voicePlayingKey == key else { return }
                switch result {
                case .success(let data):
                    self.cacheVoiceAudioData(data, forKey: message.audioKey ?? key)
                    self.playVoiceData(data, key: key)
                case .failure:
                    self.voicePlayingKey = nil
                    self.refreshVoicePlaybackCell()
                    BearyToast.show(in: self.view, message: NSLocalizedString("dm.voice.load_failed", comment: ""))
                }
            }
        }
    }

    private func playVoiceData(_ data: Data, key: String) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.play_failed", comment: ""))
            return
        }
        guard let player = try? AVAudioPlayer(data: data) else {
            BearyToast.show(in: view, message: NSLocalizedString("dm.voice.play_failed", comment: ""))
            return
        }
        voicePlayer = player
        voicePlayingKey = key
        player.prepareToPlay()
        player.play()
        ensureVoiceInterruptionObserver()
        voicePlaybackTimer?.invalidate()
        voicePlaybackTimer = Timer.scheduledTimer(withTimeInterval: Self.voiceMeterInterval, repeats: true) { [weak self] _ in
            self?.voicePlaybackTick()
        }
        refreshVoicePlaybackCell()
    }

    /// 播放计时（0.1s 一拍）：只刷新在播行的进度；播完即停（不靠 delegate，
    /// 免得再给页面加协议）。
    private func voicePlaybackTick() {
        guard let player = voicePlayer else { return }
        if !player.isPlaying {
            stopVoicePlayback()
            return
        }
        refreshVoicePlaybackCell()
    }

    private func stopVoicePlayback() {
        voicePlaybackTimer?.invalidate()
        voicePlaybackTimer = nil
        voicePlayer?.stop()
        voicePlayer = nil
        voicePlayingKey = nil
        refreshVoicePlaybackCell()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch { }
    }

    /// 刷新在播行的语音 UI（只动可见 cell，不 reloadRows、不动滚动位置）。
    private func refreshVoicePlaybackCell() {
        for cell in tableView.visibleCells {
            guard let voiceCell = cell as? BearyDMMessageCell else { continue }
            voiceCell.refreshVoicePlaybackState(playingKey: voicePlayingKey, progress: voicePlaybackProgress())
        }
    }

    /// 来电／系统打断：播放与录音都停（录音作废，见 discardVoiceRecording）。
    private func ensureVoiceInterruptionObserver() {
        guard voiceInterruptionObserver == nil else { return }
        voiceInterruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self = self else { return }
            guard let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
            if type == .began {
                self.stopVoicePlayback()
                self.discardVoiceRecording()
            }
        }
    }

    /// 下载音频的磁盘缓存（Caches/beary_dm_audio/<key>.m4a，key 里的 / 换成 _）。
    private func voiceAudioCacheURL(forKey key: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("beary_dm_audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = key.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(safe + ".m4a")
    }

    private func cacheVoiceAudioData(_ data: Data, forKey key: String) {
        guard let url = voiceAudioCacheURL(forKey: key) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 语音波形采样：待发行用录音时采的音量（内存缓存）或落盘音频现算；
    /// 服务端行用下载音频现算（下载即进磁盘缓存）。解析在后台做，回主线程
    /// 刷新本行；解析失败给一组平顶占位条，气泡不留空。
    private func voiceSamplesForRow(_ message: BearyAPI.DMMessage, completion: @escaping ([CGFloat]) -> Void) {
        let cacheKey = message.audioKey ?? message.localKey ?? ""
        if !cacheKey.isEmpty, let cached = voiceSamplesCache[cacheKey] {
            completion(cached)
            return
        }
        if let localKey = message.localKey, let url = pendingLocalAudio[localKey] {
            resolveVoiceSamples(fromFile: url, cacheKey: cacheKey, completion: completion)
            return
        }
        if let localKey = message.localKey, let data = BearyDMStore.pendingAudioData(localKey: localKey) {
            if let url = voiceAudioCacheURL(forKey: localKey) {
                try? data.write(to: url, options: .atomic)
                resolveVoiceSamples(fromFile: url, cacheKey: cacheKey, completion: completion)
                return
            }
        }
        if let audioKey = message.audioKey,
           let cacheURL = voiceAudioCacheURL(forKey: audioKey),
           FileManager.default.fileExists(atPath: cacheURL.path) {
            resolveVoiceSamples(fromFile: cacheURL, cacheKey: cacheKey, completion: completion)
            return
        }
        guard let urlString = message.audioUrl, !urlString.isEmpty else {
            completion(Self.voicePlaceholderSamples)
            return
        }
        BearyAPI.shared.downloadDMAudio(urlString: urlString) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let data):
                self.cacheVoiceAudioData(data, forKey: message.audioKey ?? cacheKey)
                if let url = self.voiceAudioCacheURL(forKey: message.audioKey ?? cacheKey) {
                    self.resolveVoiceSamples(fromFile: url, cacheKey: cacheKey, completion: completion)
                } else {
                    DispatchQueue.main.async { completion(Self.voicePlaceholderSamples) }
                }
            case .failure:
                DispatchQueue.main.async { completion(Self.voicePlaceholderSamples) }
            }
        }
    }

    private func resolveVoiceSamples(fromFile url: URL, cacheKey: String, completion: @escaping ([CGFloat]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let samples = BearyVoiceSamples.peaks(from: url, count: Self.voiceWaveformBarCount)
            let final = samples.isEmpty ? Self.voicePlaceholderSamples : samples
            DispatchQueue.main.async {
                if !cacheKey.isEmpty {
                    self?.voiceSamplesCache[cacheKey] = final
                }
                completion(final)
            }
        }
    }

    @objc private func plusButtonTapped() {
        guard !sessionClosed, !dmNotAllowed else { return }
        guard SessionManager.shared.isLoggedIn else {
            onRequireLogin?()
            return
        }
        guard ensureIdentityCurrent() else { return }
        // 图片选择器：左上角相机画面＋最近照片网格（预览 v11）；选图／拍照
        // 都走现有发图入口，不另开上传路。
        BearyDMPhotoPicker.show(from: self, onPickImageData: { [weak self] data in
            self?.sendPickedImage(data: data)
        }, onPickImage: { [weak self] image in
            self?.sendPickedUIImage(image)
        })
    }

    /// 拍到的图发送：按 UIImage 压 1600px JPEG 发（仍走同一
    /// startImageSend 入口，不另开上传路）。
    private func sendPickedUIImage(_ image: UIImage) {
        guard let jpeg = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
              let thumbData = BearyImagePrep.thumbData(image, maxSide: 480) else {
            BearyToast.show(in: view, message: NSLocalizedString("dm.image.send_failed", comment: ""))
            return
        }
        startImageSend(prepared: (data: jpeg.data, mimeType: "image/jpeg", width: jpeg.w, height: jpeg.h), image: image, thumbData: thumbData)
    }

    /// 私信发图预处理（日记图片约束同款，后台队列做，不卡主线程）：原图
    /// ≤5MB 且格式在允许集（HEIC/JPEG/PNG/WebP）时发原图（先剥 GPS，
    /// 剥失败回落压缩）；否则压成 1600px JPEG。缩略图一律客户端现压
    ///（480px JPEG），与日记上传共用 BearyImagePrep。
    private func sendPickedImage(data: Data) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            guard let image = UIImage(data: data) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    BearyToast.show(in: self.view, message: NSLocalizedString("dm.image.send_failed", comment: ""))
                }
                return
            }
            let prepared: (data: Data, mimeType: String, width: Int, height: Int)?
            if data.count <= Self.maxOriginalImageBytes,
               let mime = BearyImagePrep.mimeType(of: data),
               BearyImagePrep.originalUploadMimeTypes.contains(mime),
               let stripped = BearyImagePrep.strippedGPSData(data),
               let size = BearyImagePrep.pixelSize(of: stripped) {
                prepared = (data: stripped, mimeType: mime, width: size.width, height: size.height)
            } else if let jpeg = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92) {
                prepared = (data: jpeg.data, mimeType: "image/jpeg", width: jpeg.w, height: jpeg.h)
            } else {
                prepared = nil
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard let prepared = prepared,
                      let thumbData = BearyImagePrep.thumbData(image, maxSide: 480) else {
                    BearyToast.show(in: self.view, message: NSLocalizedString("dm.image.send_failed", comment: ""))
                    return
                }
                self.startImageSend(prepared: prepared, image: image, thumbData: thumbData)
            }
        }
    }

    /// 图片发送（乐观）：先把本地图落行、待发落盘，再后台上传拿 key、
    /// 最后调 dm/send 带 image_key。上传失败即失败态（alert 点按重发，
    /// 重发时有 key 只重发消息、无 key 凭内存图重传）；超时／401／403
    /// 走文本同款撤行口径。入场动效归 animateLastMineRow（与文本同款）。
    private func startImageSend(prepared: (data: Data, mimeType: String, width: Int, height: Int), image: UIImage, thumbData: Data) {
        guard let userId = peer.id, !sessionClosed, !dmNotAllowed else { return }
        guard SessionManager.shared.isLoggedIn else {
            onRequireLogin?()
            return
        }
        guard ensureIdentityCurrent() else { return }
        guard let myId = storeAccountId else {
            onRequireLogin?()
            return
        }
        let key = UUID().uuidString
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let temp = BearyAPI.DMMessage(id: nil, senderId: myId, fromMe: true, body: "", createdAt: nowMs, localKey: key)
        let pending = BearyDMStore.PendingSend(localKey: key, peerId: userId, body: "", createdAt: nowMs, status: .sending)
        pendingLocalImages[key] = image
        // 待发图片字节落盘：上传失败／退出重进／重启后凭盘上字节回显与
        // 重传，不再只活在内存里（修“发不出去的图片退出再进就没了”）。
        BearyDMStore.savePendingImageData(localKey: key, data: prepared.data)
        let submitAccountId = storeAccountId
        let submitEpoch = BearyAPI.shared.authEpoch
        BearyDMStore.savePending(pending, accountId: storeAccountId) { [weak self] saved in
            guard let self = self else { return }
            guard saved else {
                self.pendingLocalImages.removeValue(forKey: key)
                BearyDMStore.removePendingImageData(localKey: key)
                BearyToast.show(in: self.view, message: NSLocalizedString("dm.presend_save_failed", comment: ""))
                return
            }
            guard self.isRequestCurrent(accountId: submitAccountId, epoch: submitEpoch) else { return }
            self.messages.append(temp)
            // 本地优先：待发已落盘，通知消息页会话列表立刻刷新本地行（不走网络）。
            NotificationCenter.default.post(name: .bearyDMMessageSent, object: nil)
            self.fadedRowKeys.insert("msg-pending-\(key)")
            self.updateEmptyState()
            self.tableView.reloadData()
            self.scrollToBottomIfNeeded()
            self.animateLastMineRow()
            self.updateUnrepliedHint()
            self.uploadImageForPending(key: key, prepared: prepared, thumbData: thumbData)
        }
    }

    /// 图片上传＋发送：上传拿 key 后先把 key 写回待发行与待发记录
    /// （重发／重启恢复凭它，不再重传），再调 dm/send。上传失败即
    /// 失败态（alert 点按重发）；发送回包口径与文本 sendTapped 同款。
    private func uploadImageForPending(key: String, prepared: (data: Data, mimeType: String, width: Int, height: Int), thumbData: Data) {
        guard let userId = peer.id else { return }
        guard !imageUploadingKeys.contains(key) else { return }
        imageUploadingKeys.insert(key)
        let dataUrl = BearyImagePrep.dataURL(prepared.data, mimeType: prepared.mimeType)
        let thumbDataUrl = BearyImagePrep.dataURL(thumbData)
        let requestAccountId = storeAccountId
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.uploadImage(dataUrl: dataUrl, width: prepared.width, height: prepared.height, thumbDataUrl: thumbDataUrl) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.imageUploadingKeys.remove(key)
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                switch result {
                case .success(let resp):
                    guard let imageKey = resp.key, !imageKey.isEmpty else {
                        self.markImageSendFailed(key: key)
                        return
                    }
                    if let row = self.messages.firstIndex(where: { $0.localKey == key }) {
                        self.messages[row].imageKey = imageKey
                        self.messages[row].imageW = prepared.width
                        self.messages[row].imageH = prepared.height
                    }
                    if let temp = self.messages.first(where: { $0.localKey == key }) {
                        let pending = BearyDMStore.PendingSend(localKey: key, peerId: userId, body: temp.body ?? "", createdAt: temp.createdAt ?? Int(Date().timeIntervalSince1970 * 1000), status: .sending, imageKey: imageKey, imageW: prepared.width, imageH: prepared.height)
                        BearyDMStore.savePending(pending, accountId: self.storeAccountId)
                    }
                    self.reloadPendingRow(key: key)
                    self.sendImageMessage(key: key, userId: userId, imageKey: imageKey, width: prepared.width, height: prepared.height)
                case .failure(let error):
                    self.markImageSendFailed(key: key, quotaExceeded: error.isStorageQuotaExceeded)
                }
            }
        }
    }

    /// 图片消息发送：body 为空串，image_key／宽高随请求带给服务端
    ///（旧服务端忽略图片字段，只丢图、消息照发——不同于文本的空串拦截，
    /// 服务端新口径是有 image_key 即放行）。
    private func sendImageMessage(key: String, userId: Int, imageKey: String, width: Int, height: Int) {
        let requestAccountId = storeAccountId
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.sendDM(userId: userId, body: "", clientMessageId: key, imageKey: imageKey, imageW: width, imageH: height) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                self.handleImageSendResult(key: key, result: result)
            }
        }
    }

    /// 图片消息发送回包（与文本 sendTapped 同款口径）：成功靠重拉认领；
    /// 401／档位 403／其他 403／超时走撤行，确认未送达走失败态。
    private func handleImageSendResult(key: String, result: Result<BearyAPI.FriendOkResponse, APIError>) {
        switch result {
        case .success:
            dmNotAllowed = false
            updatePermBanner()
            loadLatest()
        case .failure(let error):
            if case .unauthorized = error {
                removePendingSend(key: key, restoreDraft: true)
                onRequireLogin?()
            } else if error.isDMNotAllowed {
                removePendingSend(key: key, restoreDraft: true)
                dmNotAllowed = true
                updatePermBanner()
            } else if error.isPermissionDenied {
                removePendingSend(key: key, restoreDraft: true)
                sessionClosed = true
                inputTextView.isEditable = false
                updateSendButton()
                updateEmptyState()
            } else if error.isTimeoutOrUnknownResult {
                removePendingSend(key: key, restoreDraft: true)
                BearyToast.show(in: view, message: NSLocalizedString("dm.send.unknown_result", comment: ""))
            } else {
                markImageSendFailed(key: key)
            }
        }
    }

    /// 图片发送失败态（上传失败／确认未送达）：行留原地、侧边出 alert
    /// 图标点按重发（文本失败态同款），另 toast 一句。存储已满时 toast
    /// 改报满额原因（重试也一定失败，用户须先删照片或找 Beary 团队加容量）。
    private func markImageSendFailed(key: String, quotaExceeded: Bool = false) {
        failedSendKeys.insert(key)
        let accountId = storeAccountId
        BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) { saved in
            if !saved { BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) }
        }
        reloadPendingRow(key: key)
        DispatchQueue.main.async { [weak self] in self?.shakeFailedRow(key: key) }
        BearyToast.show(in: view, message: NSLocalizedString(quotaExceeded ? "server_error.storage_quota_exceeded" : "dm.image.send_failed", comment: ""))
    }

    /// 图片待发重发（文本重发不动）：已有 key（上传已成、只发送失败）
    /// 直接重发消息；无 key 时凭内存图重走上传＋发送；内存图也不在
    ///（重启后恢复的失败待发）时撤行并明说——图已不在本地，无法重传。
    private func retryImageSend(key: String, temp: BearyAPI.DMMessage) {
        guard let userId = peer.id,
              !sessionClosed, !dmNotAllowed,
              !retryingKeys.contains(key),
              SessionManager.shared.isLoggedIn else { return }
        guard ensureIdentityCurrent() else { return }
        retryingKeys.insert(key)
        failedSendKeys.remove(key)
        let retryMs = Int(Date().timeIntervalSince1970 * 1000)
        if let row = messages.firstIndex(where: { $0.localKey == key }) {
            messages[row].createdAt = retryMs
        }
        BearyDMStore.updatePendingCreatedAt(localKey: key, createdAt: retryMs, accountId: storeAccountId)
        reloadPendingRow(key: key)
        // 本地优先：重发改了待发时间，通知消息页会话列表刷新本地行。
        NotificationCenter.default.post(name: .bearyDMMessageSent, object: nil)
        if let imageKey = temp.imageKey, !imageKey.isEmpty,
           let width = temp.imageW, width > 0,
           let height = temp.imageH, height > 0 {
            // 已有 key：只重发消息。alert 在 reloadPendingRow 后已藏起，
            // 在途不再能连点，故这里即清在途锁。
            retryingKeys.remove(key)
            sendImageMessage(key: key, userId: userId, imageKey: imageKey, width: width, height: height)
            return
        }
        // 无 key：凭内存图重走上传（压缩路重编即可，原图字节已不在时走 JPEG）。
        // 内存图不在（重启后恢复的行）取落盘字节；两处都没有（本修之前的
        // 旧待发）才撤行明说。
        if pendingLocalImages[key] == nil,
           let data = BearyDMStore.pendingImageData(localKey: key),
           let diskImage = UIImage(data: data) {
            pendingLocalImages[key] = diskImage
        }
        guard let image = pendingLocalImages[key] else {
            retryingKeys.remove(key)
            removePendingSend(key: key, restoreDraft: false)
            BearyToast.show(in: view, message: NSLocalizedString("dm.image.not_available", comment: ""))
            return
        }
        guard let jpeg = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
              let thumbData = BearyImagePrep.thumbData(image, maxSide: 480) else {
            retryingKeys.remove(key)
            markImageSendFailed(key: key)
            return
        }
        retryingKeys.remove(key)
        uploadImageForPending(key: key, prepared: (data: jpeg.data, mimeType: "image/jpeg", width: jpeg.w, height: jpeg.h), thumbData: thumbData)
    }

    /// 图片灯箱：待发本地图走本地图模式；服务端行走 key 模式（灯箱内按
    /// key 直链取全图，DM 双方可取）。originFrame 不传，走淡入兜底。
    private func openImageViewer(for message: BearyAPI.DMMessage, localImage: UIImage?) {
        if let localImage {
            presentImageViewer(startIndex: 0, localImages: [localImage])
        } else if let key = message.imageKey, !key.isEmpty {
            presentImageViewer(imageKeys: [key], startIndex: 0)
        }
    }

    /// 最新页：服务端按 id 倒序下发，展示时反转为正序；成功后只在已到底部时清未读
    ///（读旧消息时回包不标已读，等用户点 pill 或手动滚到底再标，见 applyMerged 尾巴）。
    /// 根因补全：后端 history 只给 from_me、不给 sender_id，入库前须把
    /// senderId 补全（自己发 = 本人 id，否则 = 对方 id），否则本地 store
    /// 会把无 senderId 的行当脏行跳过，整页历史永远显空态。
    private func resolvedSenders(_ messages: [BearyAPI.DMMessage]) -> [BearyAPI.DMMessage] {
        let myId = storeAccountId
        let peerId = peer.id
        return messages.map { m in
            guard m.senderId == nil else { return m }
            var fixed = m
            fixed.senderId = (m.fromMe == true) ? myId : peerId
            return fixed
        }
    }

    /// 首屏加载态断言：只在本地读盘回包后（localMessagesLoaded）才按
    /// “首次请求且尚无消息”立起。viewDidLoad 里 loadLatest() 与本地
    /// 读盘同起：读盘异步回包晚于同步的 loadLatest()，不等回包就断言，
    /// 本地有消息也会先闪一下加载态再被盖住。
    private func showFirstLoadStateIfNeeded() {
        guard firstLoadPending && localMessagesLoaded && messages.isEmpty && !isCustomPullRefreshing else { return }
        // 首载改骨架行：首次无本地消息时出 3 行气泡骨架（下拉刷新自带转圈时不叠加）；
        // 有本地消息时不遮内容，后台刷新完直接换行。
        emptyLabel.isHidden = true
        emptyStateView.isHidden = true
        loadFailedStateView.isHidden = true
        tableView.reloadData()
    }

    private func loadLatest() {
        guard let userId = peer.id else {
            endCustomPullRefresh()
            return
        }
        if requireLoginOrEndRefreshing(endRefreshing: self.endCustomPullRefresh, onRequireLogin: onRequireLogin) { return }
        guard ensureIdentityCurrent() else {
            endCustomPullRefresh()
            return
        }
        // 分开加载态：翻旧在途时下拉刷新不再被共用锁静默吞掉——排队，
        // 刷新控件保持转圈（可见反馈），翻旧结束即跑这次刷新；
        // 翻旧在途蕴含 hasMoreOlder（loadOlder 守卫），无更早消息时翻旧根本跑不起来，
        // 正常刷新路径不受影响。最新页本身在途时同样不断刷新控件，
        // 等在途那次结束（它会 endCustomPullRefresh），不另排队。
        if olderLoading {
            refreshQueued = true
            return
        }
        // 最新页在途时记一次待补刷新、不 endCustomPullRefresh——在途那次结束时
        // endCustomPullRefresh 并补跑这次刷新（#727“最新页在途同样不断刷新控件”口径；
        // M3：否则发送成功调 loadLatest 会被静默吞掉，待发一直挂发送态）。
        // 翻旧在途的跳过走上面排队路，同样不断刷新控件。
        if latestLoading {
            refreshQueued = true
            return
        }
        latestLoading = true
        loadFailed = false
        // 审计第 19 项：首次无本地消息才显加载态；有本地消息时先显旧消息、
        // 后台刷新（不遮内容）。下拉刷新自带转圈时不叠加；发送成功后的重拉
        // 此时 firstLoadPending 已为 false，同样不遮内容（#668 回显口径不动）。
        // 缓存优先第 8 条：断言等本地读盘回包后再做（见 showFirstLoadStateIfNeeded），
        // 本地有消息时不再先闪一下加载态。
        showFirstLoadStateIfNeeded()
        // A6：位置只在回包时复查——请求在途期间用户可能滑离底部，
        // 发请求前拍的旧值不能再决定是否滚到底。锚点与底部态都在回包当刻、
        // 应用新消息之前一次性拍定（见 applyMerged 开头）；新消息计数以请求前
        // 的最大服务端 id 为界，待发行无 id、不计入。
        let hadMessagesBeforeFetch = !messages.isEmpty
        let previousMaxMessageId = messages.compactMap(\.id).max()
        // 请求时捕获账号 + 代次：回包时任一不匹配即丢弃（见 isRequestCurrent）。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.fetchDMHistory(userId: userId, limit: 30) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 切号夹在拉取与回包之间时，旧回包不得写盘、不得改表：
                // 只复位加载态即返回，关页由账号变化广播负责。
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else {
                    self.latestLoading = false
                    self.endCustomPullRefresh()
                    return
                }
                self.latestLoading = false
                self.endCustomPullRefresh()
                switch result {
                case .success(let history):
                    // 第二批体验检查第 9 项：成功一次即复位退避；退避中成功时
                    // 重排 timer，把已按 300 秒排好的下一拍拉回正常节拍
                    //（页面不可见时不重排，离页已停轮询，回来由 viewWillAppear 重开）。
                    let wasBackedOff = self.pollFailureCount > 0
                    self.pollFailureCount = 0
                    if wasBackedOff && self.view.window != nil {
                        self.startPolling()
                    }
                    // 成功即会话打开：清掉权限横幅与关闭态，恢复输入。
                    self.dmNotAllowed = false
                    self.sessionClosed = false
                    self.inputTextView.isEditable = true
                    self.updatePermBanner()
                    // 2026-11-04 乐观发送：先留住待发行，再用服务端行覆盖，
                    // 最后配对认领——已送达的待发丢弃（服务端行已在列表里），
                    // 未认领的（在途/失败）重新拼到末尾，刷新不得吞掉它们。
                    // 审计四轮增量 12：待发在回包时刻才取——请求在途时新建或
                    // 恢复的待发也须留住，请求前取值会被整表覆盖吞掉。
                    let fetched = self.resolvedSenders(Array(history.resolvedMessages.reversed()))
                    // 落盘与刷新分两路：本地库已损坏时（A2）不调 saveMessages，
                    // 直接用已拉到的消息刷新；其余走原 saveMessages 回包合并；
                    // 两路共享同一套刷新尾巴（锚点保位、新消息 pill、重标已读）。
                    let applyMerged: ([BearyAPI.DMMessage]) -> Void = { [weak self] merged in
                        guard let self = self else { return }
                        // 切号夹在网络回包与落盘合并之间时，旧合并结果不得改表：
                        // 回包时的校验已过去，更新界面前再验一次账号与代次。
                        guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                        // 审计 11-8：锚点（首个可见行 + 视口内偏移）与底部态在回包当刻、
                        // 应用新消息之前一次性拍定——此时表仍显示旧数据、messages 仍是旧数组，
                        // 锚点行号与旧表一致；底部态按旧表高算。请求前拍的值在途期间用户滚动
                        // 后即过期；reload 后再按新表高判底部，会把在底部的用户误判为离底。
                        // 首拉/空表不记锚点（沿用旧口径：首拉即到底）。
                        let responseAnchorIndexPath = self.tableView.indexPathsForVisibleRows?.sorted().first
                        let responseAnchorMessageId = responseAnchorIndexPath.flatMap { $0.row < self.messages.count ? self.messages[$0.row].id : nil }
                        let responseAnchorViewportOffset: CGFloat = {
                            guard let responseAnchorIndexPath = responseAnchorIndexPath else { return 0 }
                            let rect = self.tableView.rectForRow(at: responseAnchorIndexPath)
                            return rect.origin.y - self.tableView.contentOffset.y
                        }()
                        let wasNearBottomBeforeReload = self.isNearBottom()
                        let pending = self.pendingTemps()
                        self.messages = merged
                        self.reconcilePendingSends(pending)
                        // 新到的对方消息可能解除加号隐藏（对方一回即实时恢复）。
                        self.updatePlusButtonVisibility(animated: true)
                        self.hasMoreOlder = history.resolvedMessages.count >= 30
                        self.loadFailed = false
                        self.firstLoadPending = false
                        self.updateEmptyState()
                        // 位置已在 applyMerged 开头拍定（回包当刻的锚点与底部态）；
                        // 这里只记回包当刻的偏移与表高，供锚点丢失时按插入高度平移视口。
                        let responseOffsetY = self.tableView.contentOffset.y
                        let oldHeight = self.tableView.contentSize.height
                        self.tableView.reloadData()
                        self.tableView.layoutIfNeeded()
                        // 新到的对方消息数（相对请求前最大 id）：只读旧消息时才进 pill。
                        let freshNewCount: Int = {
                            guard hadMessagesBeforeFetch, let prevMax = previousMaxMessageId else { return 0 }
                            let myId = SessionManager.shared.currentUser?.id
                            return self.messages.filter {
                                ($0.id ?? Int.min) > prevMax && $0.senderId != nil && $0.senderId != myId
                            }.count
                        }()
                        // 首拉/空表（沿用旧口径：空表 isNearBottom 恒真，首拉即到底）
                        // 或回包当刻（reload 前）仍在底部：直接接上，不动 pill 之外任何东西。
                        // 注意：底部态须用 reload 前拍的值——reload 后新消息已撑高表，
                        // 再按新表高判会把在底部的用户误判为离底。
                        let atBottomNow = !hadMessagesBeforeFetch || wasNearBottomBeforeReload
                        if atBottomNow {
                            self.scrollToBottomIfNeeded()
                            self.setNewMessagePillVisible(false)
                        } else if let anchorId = responseAnchorMessageId,
                                  let anchorIndex = self.messages.firstIndex(where: { $0.id == anchorId }) {
                            // 读旧消息：回包当刻的锚点行复位，视口内容原地不动——不滚、不打断待发气泡。
                            let rect = self.tableView.rectForRow(at: IndexPath(row: anchorIndex, section: 0))
                            self.tableView.contentOffset = CGPoint(x: 0, y: rect.origin.y - responseAnchorViewportOffset)
                        } else {
                            // 锚点行已不在新表里：按插入高度平移当刻视口，内容仍原地不动。
                            let delta = self.tableView.contentSize.height - oldHeight
                            self.tableView.contentOffset = CGPoint(x: 0, y: responseOffsetY + delta)
                        }
                        if !atBottomNow, freshNewCount > 0 {
                            // 读旧消息且有新到的对方消息：出带计数的入口，点按才跳。
                            self.showNewMessagePill(count: self.pendingNewMessageCount + freshNewCount)
                        }
                        // 新到的对方消息只放行再标、不立即标：didMarkRead 复位后，
                        // 标已读只在用户实际在底部时发生（本回包已到底即下面标；
                        // 读旧消息时 pill 已出、未读保留，等用户点 pill 或手动滚到底再标）。
                        let latestPeerId = self.messages.last(where: { $0.senderId != nil && $0.senderId != self.storeAccountId })?.id
                        if let latestPeerId = latestPeerId, latestPeerId != self.lastMarkedReadMessageId {
                            self.didMarkRead = false
                        }
                        if atBottomNow {
                            // 已在底部：最新消息就在眼前，以当时最新对方消息 id 为准标已读。
                            self.markReadIfNeeded()
                        }
                        // M3 待补刷新：在途期间攒下的那次刷新现在补跑（发送成功撞上
                        // 在途最新页、或下拉刷新撞上在途最新页，都靠它不丢）。
                        if self.refreshQueued {
                            self.refreshQueued = false
                            self.loadLatest()
                        }
                    }
                    // 第 17 轮 #9：损坏检查并入同次存储操作——persistMessages 在
                    // ioQueue 上一次操作内完成损坏判定（走内存索引，已缓存时零读盘）
                    // ＋合并＋写盘，不再先调 isCorrupt 整文件预检一遍。
                    // 损坏分支语义不变：只用已拉到的消息刷新，不写盘。
                    BearyDMStore.persistMessages(accountId: self.storeAccountId, peer: self.peer, messages: fetched) { [weak self] outcome in
                        guard let self = self else { return }
                        // 落盘回调在后台队列跑：切号夹在回包与回调之间时旧结果不得
                        // 刷新界面、不得弹 toast，更新界面前再验一次账号与代次。
                        guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                        switch outcome {
                        case .corrupt:
                            // A2：旧库暂时读不出——不写盘（空字典重建整份账号档案会抹掉
                            // 其他会话的本地历史），也不从损坏的库重读（读失败返空字典会
                            // 把刚拉到的消息读丢）；已拉到的消息先在会话里显示，原件留给后续恢复。
                            // 第 18 轮第 10 项：内存里已翻出的旧页须按 id 并进来（同 loadOlder
                            // 损坏分支口径）——直接用最新页覆盖会把旧页读丢；待发行先摘出
                            //（localKey），同 id 以服务端新行为准、无 id 行保留。
                            let base = self.messages.filter { $0.localKey == nil }
                            let fetchedIds = Set(fetched.compactMap { $0.id })
                            let kept = base.filter { $0.id == nil || !fetchedIds.contains($0.id!) }
                            applyMerged((kept + fetched).sorted { ($0.id ?? 0) < ($1.id ?? 0) })
                            BearyToast.show(in: self.view, message: "手机里的旧消息暂时读不出来")
                        case .merged(let merged, let saved):
                            // 写盘失败不再静默：服务端数据仍展示（内存值），但置失败态＋toast，
                            // 下拉刷新可重试（重拉即重写盘）；空消息时失败态走加载失败重试入口。
                            applyMerged(merged)
                            if !saved {
                                self.loadFailed = true
                                self.updateEmptyState()
                                BearyToast.show(in: self.view, message: "本地保存失败，下拉刷新可重试")
                            }
                        }
                    }
                case .failure(let error):
                    if error.isDMNotAllowed {
                        // 档位不允许：横幅 + 禁用，不走“会话已关闭”（那是拉黑路径）。
                        // 审计第 9 项：带业务码的 403 也经此分支——.server 既保留
                        // 业务码又保留 HTTP 状态，.server("dm_not_allowed", 403) 不再漏网。
                        self.dmNotAllowed = true
                        self.updatePermBanner()
                    } else if error.isPermissionDenied {
                        // 审计第 9 项：带业务码的 403 同样进会话关闭＋禁用输入；
                        // 其余 .server 错误（非 403）不在此列，仍只走 loadFailed。
                        self.sessionClosed = true
                        self.inputTextView.isEditable = false
                        self.updateSendButton()
                    }
                    self.loadFailed = true
                    // 首拉失败：骨架行已在屏（firstLoadPending 仍为 true 时），
                    // 先记下、再清旗标并重刷表，骨架退、失败态才接得上；
                    // 非首拉失败不重刷，不动已有内容与滚动位置。
                    let wasShowingSkeleton = self.showingSkeleton
                    self.firstLoadPending = false
                    self.updateEmptyState()
                    if wasShowingSkeleton {
                        self.tableView.reloadData()
                    }
                    // 第二批体验检查第 9 项：连续失败即退避——次数 +1 并按新
                    // 间隔重排下一拍（页面不可见时不重排，离页已停轮询）；
                    // 排队的刷新不再失败当刻立即重跑（弱网下会连着再败一次），
                    // 它的“取最新”意图由退避后的下一拍承接，不丢。
                    self.pollFailureCount += 1
                    self.refreshQueued = false
                    if self.view.window != nil {
                        self.startPolling()
                    }
                }
            }
        }
    }

    /// 向上翻 older：before_id 取最旧一条 id；写盘完成、换数据前在同一主线程
    /// 时刻重采样当前首个可见消息及其视口内偏移，更新后按该消息的新位置补偿
    /// （前插行会把绝对位置顶下去，补偿后用户看到的内容原地不动）；
    /// 回包时取的视口值在异步写盘窗口内可能已过期（用户继续滚动），
    /// 不再用它覆盖位置；锚点消息已不在新表里时才按写盘完成时刻的视口
    /// 平移插入高度。
    /// 翻旧失败自动重试一次：约 1 秒后静默重拉 loadOlder()，浮标不切加载转圈
    /// （失败态留着、用户基本看不到加载态；成功浮标自收起、失败浮标仍在）。
    /// 只约一次——成功或手动翻旧清零后才可再约；触发时 loadOlder() 自带
    /// !olderLoading／!latestLoading／hasMoreOlder 门，在途不重复发；
    /// 页面已走（weak self 为空）不发请求。
    private func scheduleOlderAutoRetryOnce() {
        guard !olderAutoRetryUsed else { return }
        olderAutoRetryUsed = true
        olderAutoRetryWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, SessionManager.shared.isLoggedIn else { return }
            self.olderAutoRetryWorkItem = nil
            self.loadOlder(isAutoRetry: true)
        }
        olderAutoRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: workItem)
    }

    private func loadOlder(isAutoRetry: Bool = false) {
        // 数据互斥仍保留单向旧口径：最新页在途时翻旧不并发（等下次滚动再触发），
        // 避免两路回包交错改表；反向（翻旧在途时下拉刷新）不再静默吞，见 loadLatest 的排队。
        guard let userId = peer.id, !olderLoading, !latestLoading, hasMoreOlder,
              let oldestId = messages.first?.id else { return }
        guard ensureIdentityCurrent() else { return }
        // 手动翻旧（点按浮标／滚动到顶）开启新一轮：本次失败仍可自动重试一次；
        // 自动重试本身不重置，否则它的失败会再约一次、无限续杯。
        if !isAutoRetry {
            olderAutoRetryUsed = false
        }
        olderLoading = true
        // 自动重试是静默的：浮标保持“加载失败，点按重试”，不切加载转圈；
        // 成功浮标自收起、失败浮标仍在，用户基本看不到加载态。
        if !isAutoRetry {
            setOlderLoadingState(loading: true, failed: false)
        }
        // 请求时捕获账号 + 代次：回包时任一不匹配即丢弃（见 isRequestCurrent）。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.fetchDMHistory(userId: userId, beforeId: oldestId, limit: 30) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 旧回包丢弃：只复位加载态（浮标收起）；排队过的下拉刷新照常补跑
                //（loadLatest 入口会再校验身份），不写盘、不改表。
                guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else {
                    self.olderLoading = false
                    self.setOlderLoadingState(loading: false, failed: false)
                    if self.refreshQueued {
                        self.refreshQueued = false
                        self.loadLatest()
                    }
                    return
                }
                switch result {
                case .success(let history):
                    // 视口锚点不在回包时拍定：异步写盘窗口内用户可能继续滚动，
                    // 回包时的值到换数据时已过期；改在 applyMerged 开头重采样。
                    let older = self.resolvedSenders(Array(history.resolvedMessages.reversed()))
                    self.hasMoreOlder = history.resolvedMessages.count >= 30
                    // 2026-11-04 乐观发送：翻旧回包同样先留住待发行再拼回末尾，
                    // 否则在途/失败的待发会被整表覆盖吞掉（翻旧取的是更早页，
                    // 不可能含待发，无需配对认领、直接拼回）。
                    // 落盘分两路：本地库已损坏时（A2）不调 saveMessages，直接把
                    // 已拉到的更早消息并入内存会话；其余走原 saveMessages 回包
                    // 合并；两路共享同一套刷新尾巴（锚点保位、排队刷新）。
                    let applyMerged: ([BearyAPI.DMMessage]) -> Void = { [weak self] merged in
                        guard let self = self else { return }
                        // 写盘完成时刻重采样（与 loadLatest 同口径）：在换数据、更新表格
                        // 前的同一主线程时刻拍定当前首个可见消息、其视口内偏移与旧表高；
                        // 更新后按该消息的新位置补偿，拖动期间的相对位移一并保留。
                        let freshAnchorIndexPath = self.tableView.indexPathsForVisibleRows?.sorted().first
                        let freshAnchorMessage = freshAnchorIndexPath.flatMap { $0.row < self.messages.count ? self.messages[$0.row] : nil }
                        let freshAnchorMessageId = freshAnchorMessage?.id
                        // 待发消息没有服务端 id：用本地临时键 localKey 作稳定锚点，
                        // 更新后待发仍拼在表尾（pendingTemps），可按 localKey 复位，
                        // 减少落入高度差兜底的机会。
                        let freshAnchorLocalKey = freshAnchorMessageId == nil ? freshAnchorMessage?.localKey : nil
                        let freshAnchorViewportOffset: CGFloat = {
                            guard let freshAnchorIndexPath = freshAnchorIndexPath else { return 0 }
                            let rect = self.tableView.rectForRow(at: freshAnchorIndexPath)
                            return rect.origin.y - self.tableView.contentOffset.y
                        }()
                        let freshOffsetY = self.tableView.contentOffset.y
                        // 旧表高与 freshOffsetY 同一时刻拍定：请求发出时取的表高
                        // 在网络＋写盘窗口内可能已过期（可见 cell 图片加载改行高），
                        // 兜底的 delta 须用换数据前的这一刻作基线。
                        let freshOldHeight = self.tableView.contentSize.height
                        let pending = self.pendingTemps()
                        self.messages = merged
                        self.messages += pending
                        // 翻出的更早消息里可能有对方的首次回复：加号门控重算。
                        self.updatePlusButtonVisibility(animated: false)
                        self.tableView.reloadData()
                        self.tableView.layoutIfNeeded()
                        // 第 17 轮 #8：翻旧加载标记持有到落盘＋界面更新完成——
                        // 回包一到就清会在落盘窗口内让滚动再次触发同游标翻页；
                        // 此处 reloadData＋layout 已完成，方可放行。
                        self.olderLoading = false
                        self.setOlderLoadingState(loading: false, failed: false)
                        // 翻旧成功即清零：待发的自动重试取消，本轮不再补发。
                        self.olderAutoRetryWorkItem?.cancel()
                        self.olderAutoRetryWorkItem = nil
                        self.olderAutoRetryUsed = false
                        let delta = self.tableView.contentSize.height - freshOldHeight
                        if let anchorId = freshAnchorMessageId,
                           let anchorIndex = self.messages.firstIndex(where: { $0.id == anchorId }) {
                            // 写盘完成时刻的首个可见消息复位，视口内容原地不动。
                            let rect = self.tableView.rectForRow(at: IndexPath(row: anchorIndex, section: 0))
                            self.tableView.contentOffset = CGPoint(x: 0, y: rect.origin.y - freshAnchorViewportOffset)
                        } else if let anchorKey = freshAnchorLocalKey,
                                  let anchorIndex = self.messages.firstIndex(where: { $0.localKey == anchorKey }) {
                            // 待发锚点按 localKey 复位，视口内容原地不动。
                            let rect = self.tableView.rectForRow(at: IndexPath(row: anchorIndex, section: 0))
                            self.tableView.contentOffset = CGPoint(x: 0, y: rect.origin.y - freshAnchorViewportOffset)
                        } else {
                            // 锚点消息已不在新表里：按与 freshOffsetY 同一时刻的旧表高
                            // 算插入高度，平移视口。
                            self.tableView.contentOffset = CGPoint(x: 0, y: freshOffsetY + delta)
                        }
                        // 排队过的下拉刷新：翻旧结束即跑（刷新控件一直转圈未停）。
                        if self.refreshQueued {
                            self.refreshQueued = false
                            self.loadLatest()
                        }
                    }
                    // 第 17 轮 #9：损坏检查并入同次存储操作——persistMessages 在
                    // ioQueue 上一次操作内完成损坏判定（走内存索引，已缓存时零读盘）
                    // ＋合并＋写盘，不再先调 isCorrupt 整文件预检一遍。
                    // 损坏分支语义不变：只把已拉到的更早消息并入内存会话，不写盘。
                    BearyDMStore.persistMessages(accountId: self.storeAccountId, peer: self.peer, messages: older) { [weak self] outcome in
                        guard let self = self else { return }
                        switch outcome {
                        case .corrupt:
                            // A2：同最新页——旧库损坏时不写盘、不从损坏的库重读；
                            // 已拉到的更早消息直接并入内存会话（待发行先摘出再拼回，
                            // 防重复），原件留给后续恢复。
                            let base = self.messages.filter { $0.localKey == nil }
                            applyMerged((older + base).sorted { ($0.id ?? 0) < ($1.id ?? 0) })
                            BearyToast.show(in: self.view, message: "手机里的旧消息暂时读不出来")
                        case .merged(let merged, let saved):
                            // 待发在回包时刻才取，见 loadLatest（审计四轮增量 12）。
                            // 写盘失败不再静默：服务端数据仍展示（内存值），但翻旧浮标切失败态＋toast，
                            // 点按浮标或再次滚动到顶部即重试（重拉即重写盘）。
                            applyMerged(merged)
                            if !saved {
                                self.setOlderLoadingState(loading: false, failed: true)
                                BearyToast.show(in: self.view, message: "本地保存失败，滚动可重试")
                            }
                        }
                    }
                case .failure:
                    // 审计：翻旧失败不再静默——浮标切点按重试 + toast 说明，
                    // hasMoreOlder 保持，用户再次滚动到顶部即重试（loadOlder 守卫已放行）。
                    // 第 17 轮 #8：失败亦为终态，此处清标记、放行下一次翻旧。
                    self.olderLoading = false
                    self.setOlderLoadingState(loading: false, failed: true)
                    BearyToast.show(in: self.view, message: "加载更早消息失败，滚动可重试")
                    self.scheduleOlderAutoRetryOnce()
                    // 翻旧失败也不吞排队的刷新：用户要的是最新页，照常跑。
                    if self.refreshQueued {
                        self.refreshQueued = false
                        self.loadLatest()
                    }
                }
            }
        }
    }

    /// 乐观发送（2026-11-04）：点按即上提交锁、待发先落盘——确认落盘后
    /// 才拼行、清空本次输入、发网请求，滚到底、0.22s 淡入 + 从输入条位置
    /// 上浮；请求在后台跑。成功后重拉
    /// 认领（服务端行到位即替换待发）；网络失败行侧边出 alert 图标、点按重发；
    /// 401/403/超时未知走撤行 + 草稿回填（不谎称已发、也不给会重复发出的重试）。
    @objc private func sendTapped() {
        guard let userId = peer.id, !sessionClosed, !dmNotAllowed else { return }
        let body = inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        guard !Self.messageLimit.isOverLimit(body) else {
            BearyToast.show(in: view, message: String(format: NSLocalizedString("dm.message_over_limit", comment: ""), Self.messageLimit.value))
            return
        }
        // 未回 3 条上限（M19，2026-11-29 Li 定）：非互关时对方没回之前一个会话
        // 最多发 3 条，第 4 条起拦截并讲清限制；互关不受此限制（isMutual 未确认时
        // 不拦，与加号门控同款 fail-open）。
        guard isMutual != false || unrepliedOwnCount() < 3 else {
            BearyToast.show(in: view, message: NSLocalizedString("dm.unreplied_limit", comment: ""))
            return
        }
        guard SessionManager.shared.isLoggedIn else {
            onRequireLogin?()
            return
        }
        guard ensureIdentityCurrent() else { return }
        guard let myId = storeAccountId else {
            onRequireLogin?()
            return
        }
        // 第七轮①：落盘期间拒绝再次提交（发送钮亦由 updateSendButton 禁掉，
        // 此处是最后一道防线）；锁只覆盖落盘阶段，回调确认后即释放。
        guard !isPersistingSend else { return }
        // 第七轮③：点击时捕获原始账号与代次，落盘回调中再次校验再调 sendDM。
        let submitAccountId = storeAccountId
        let submitEpoch = BearyAPI.shared.authEpoch
        // 第七轮②：捕获本次发送时的输入版本，回调凭此判断是否可清空。
        let submitInputVersion = inputVersion
        isPersistingSend = true
        updateSendButton()
        let key = UUID().uuidString
        let nowMs = Date.nowMs
        // 左滑回复：被回复的消息（仅服务端行可回复，待发行无 id 不进回复态，
        // 见 beginReply）；引用字段随待发行一起乐观展示，重发沿用同一 replyTo。
        let quoted = replyingTo
        let quotedIsMine = quoted?.senderId == myId
        let temp = BearyAPI.DMMessage(id: nil, senderId: myId, fromMe: true, body: body, createdAt: nowMs, localKey: key,
                                      replyTo: quoted?.id, replyFromMe: quoted == nil ? nil : quotedIsMine,
                                      replySenderName: quoted == nil || quotedIsMine ? nil : peer.displayName,
                                      replyBody: quoted?.body)
        // 审计四轮增量 12：待发先落盘（独立待发文件，与主库损坏保护互不干扰）——
        // 发送中/失败态被系统终止，重启后仍能恢复查看、长按复制，不自动重发。
        // 审计新一轮 #3：确认落盘后再清空输入框并发网请求——写盘失败时正文
        // 留在输入框，不把这次输入当作可恢复的待发消息。
        // 左滑回复：待发里同步记引用字段，重启恢复的待发行照常显示引用。
        let pending = BearyDMStore.PendingSend(localKey: key, peerId: userId, body: body, createdAt: nowMs, status: .sending,
                                               replyTo: temp.replyTo, replyFromMe: temp.replyFromMe,
                                               replySenderName: temp.replySenderName, replyBody: temp.replyBody)
        BearyDMStore.savePending(pending, accountId: storeAccountId) { [weak self] saved in
            guard let self = self else { return }
            // 第七轮①：落盘已确认（成功与否都有结论），释放提交锁。
            self.isPersistingSend = false
            guard saved else {
                BearyToast.show(in: self.view, message: NSLocalizedString("dm.presend_save_failed", comment: ""))
                self.updateSendButton()
                return
            }
            // 第七轮③：发前复查——点击与落盘之间切了号或重登，代次已变：
            // 不发请求、不拼行、不清空输入；待发记录已按原账号落盘，留待
            // 原账号恢复时由 loadPendings 认领（不删、不改状态）；只恢复
            // 发送钮可用态。
            guard self.isRequestCurrent(accountId: submitAccountId, epoch: submitEpoch) else {
                self.updateSendButton()
                return
            }
            self.messages.append(temp)
            // 本地优先：待发已落盘，通知消息页会话列表立刻刷新本地行（不走网络）。
            NotificationCenter.default.post(name: .bearyDMMessageSent, object: nil)
            // 入场动效归 animateLastMineRow——先记已播，免得 willDisplay
            // 的通用淡入与上浮动画抢 alpha。
            self.fadedRowKeys.insert("msg-pending-\(key)")
            // 第七轮②：只在输入未被用户改动、且当前内容仍是本次正文时才
            // 清空；落盘期间用户又打的字、或别的回调回填的草稿，一律保留。
            if self.inputVersion == submitInputVersion,
               self.inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines) == body {
                self.inputTextView.text = ""
            }
            // 左滑回复：回复已随待发行乐观上表，引用条即撤（重发沿用待发行的
            // replyTo，见 retrySend；落盘失败时引用条保留，用户可再发）。
            self.setReplying(to: nil)
            self.updateSendButton()
            self.updateInputChrome()
            self.updateInputTextViewHeight()
            self.updateEmptyState()
            self.tableView.reloadData()
            self.scrollToBottomIfNeeded()
            self.animateLastMineRow()
            self.updateUnrepliedHint()
            // 回包仍用点击时捕获的账号 + 代次校验（落盘前已复查过一次，
            // 见 isRequestCurrent）。
            let requestAccountId = submitAccountId
            let requestEpoch = submitEpoch
            // 审计第 26 轮第 5 项：把本地待发的 localKey（UUID）随请求带给服务端
            // 作客户端消息 ID，历史回包按此 ID 精确认领。
            // 左滑回复：reply_to 随请求带给服务端（旧服务端忽略本字段，只丢引用）。
            BearyAPI.shared.sendDM(userId: userId, body: body, clientMessageId: key, replyTo: quoted?.id) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    // 切号夹在发送与回包之间时旧回包直接丢弃：不撤行、不 toast、
                    // 不重拉（关页由账号变化广播负责）。
                    guard self.isRequestCurrent(accountId: requestAccountId, epoch: requestEpoch) else { return }
                    switch result {
                    case .success:
                        // 发送成功即权限无问题：横幅清掉（进页 can 误判时靠此恢复）。
                        // 审计第 17 轮第 5 项：成功不立即清待发——待 loadLatest
                        // 回包落盘后由 reconcilePendingSends 认领清理；回包
                        // 失败或关页时待发保留，之后重拉可认领。
                        self.dmNotAllowed = false
                        self.updatePermBanner()
                        self.loadLatest()
                    case .failure(let error):
                        if case .unauthorized = error {
                            self.removePendingSend(key: key, restoreDraft: true)
                            self.onRequireLogin?()
                        } else if error.isDMNotAllowed {
                            // 档位不允许：横幅 + 禁用，撤行后草稿回填输入框。
                            self.removePendingSend(key: key, restoreDraft: true)
                            self.dmNotAllowed = true
                            self.updatePermBanner()
                        } else if error.isPermissionDenied {
                            // 审计第 9 项：带业务码的 403 同样进会话关闭；其余 .server
                            // 错误不在此列，仍走下面失败 alert 分支。
                            self.removePendingSend(key: key, restoreDraft: true)
                            self.sessionClosed = true
                            self.inputTextView.isEditable = false
                            self.updateSendButton()
                            self.updateEmptyState()
                            // 审计：403 即已关闭态，不再给自相矛盾的“请重试”。
                        } else if error.isTimeoutOrUnknownResult {
                            // 超时／结果未知：可能已送达，不认失败、不给重发——撤行、
                            // 草稿回填，让用户确认对方是否已收到再决定。
                            self.removePendingSend(key: key, restoreDraft: true)
                            BearyToast.show(in: self.view, message: "发送结果未知，请确认对方是否已收到后再重发")
                        } else {
                            // 确认未送达的失败：行留在原地、侧边出 alert 图标，点按重发；
                            // M3：只让这一条摇头并提示「没发出去」，其余行不动。
                            self.failedSendKeys.insert(key)
                            let accountId = self.storeAccountId
                            BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) { saved in
                                // 审计第 18 轮 #12：写盘失败补试一次；仍失败不打扰用户，内存态已是失败态。
                                if !saved { BearyDMStore.updatePendingStatus(localKey: key, status: .failed, accountId: accountId) }
                            }
                            self.reloadPendingRow(key: key)
                            DispatchQueue.main.async { [weak self] in self?.shakeFailedRow(key: key) }
                            BearyToast.show(in: self.view, message: "没发出去")
                        }
                    }
                }
            }
        }
    }

    /// 左滑回复：引用展示名——被回复消息是自己发的显“你”，否则显对方名；
    /// 无引用（replyTo 为空或正文摘要为空）回 nil，cell 藏起引用块。
    private func quoteDisplayName(for message: BearyAPI.DMMessage) -> String? {
        guard message.replyTo != nil, message.replyBody != nil else { return nil }
        if message.replyFromMe == true { return NSLocalizedString("dm.reply.you", comment: "") }
        if let name = message.replySenderName, !name.isEmpty { return name }
        if let name = peer.displayName, !name.isEmpty { return name }
        return NSLocalizedString("dm.reply.peer_fallback", comment: "")
    }

    /// 左滑回复入口：cell 手势过阈值时调——只认服务端行（有 id），待发行
    /// 无 id 不进回复态；进回复态后输入框聚焦、键盘保持弹出。
    private func beginReply(to message: BearyAPI.DMMessage) {
        guard message.id != nil, !sessionClosed, !dmNotAllowed else { return }
        setReplying(to: message)
        inputTextView.becomeFirstResponder()
    }

    /// 回复态开关：有目标即显引用条（名字＋原文第一行＋×），无目标即收起；
    /// × 只关条、不动键盘（见 replyBarCloseTapped）。
    private func setReplying(to message: BearyAPI.DMMessage?) {
        replyingTo = message
        if let message {
            let isMine = message.senderId != nil && message.senderId == storeAccountId
            if isMine {
                replyBarNameLabel.text = NSLocalizedString("dm.reply.you", comment: "")
            } else if let name = peer.displayName, !name.isEmpty {
                replyBarNameLabel.text = name
            } else {
                replyBarNameLabel.text = NSLocalizedString("dm.reply.peer_fallback", comment: "")
            }
            replyBarBodyLabel.text = {
                let firstLine = (message.body ?? "").components(separatedBy: .newlines).first ?? ""
                // 纯图片被回复时引用条显“图片”，不留空行。
                if firstLine.isEmpty, message.imageKey != nil {
                    return NSLocalizedString("dm.image.label", comment: "")
                }
                // 纯语音被回复时引用条显“语音”，不留空行。
                if firstLine.isEmpty, message.audioDuration != nil {
                    return NSLocalizedString("dm.voice.label", comment: "")
                }
                return firstLine
            }()
            replyBarHeight?.isActive = false
            replyBarMinHeight?.isActive = true
            replyCardTopConstraint?.constant = 8
            replyBar.isHidden = false
        } else {
            replyBarHeight?.isActive = true
            replyBarMinHeight?.isActive = false
            replyCardTopConstraint?.constant = 0
            replyBar.isHidden = true
        }
        UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.normal : 0) { self.view.layoutIfNeeded() }
    }

    @objc private func replyBarCloseTapped() {
        setReplying(to: nil)
    }

    // MARK: - Table

    /// 私信时间分组阈值（2026-11-18 Li 定）：同人短时间连发归一组，时间只在
    /// 组尾那条出现一次。改阈值只改这里（毫秒）。
    private static let dmTimestampGroupWindowMs = 5 * 60 * 1000

    /// 两条消息是否属同一时间组：同人、且后一条比前一条晚不超过阈值。
    /// 时间缺失或乱序时一律不归组（各自显示时间，fail-safe）。
    private func isSameTimestampGroup(_ earlier: BearyAPI.DMMessage, _ later: BearyAPI.DMMessage) -> Bool {
        guard earlier.senderId != nil, earlier.senderId == later.senderId,
              let earlierMs = earlier.createdAt, let laterMs = later.createdAt else { return false }
        let gap = laterMs - earlierMs
        return gap >= 0 && gap <= Self.dmTimestampGroupWindowMs
    }

    /// 该行是否组尾（显示时间）：没有下一条、下一条不同人或间隔超阈值时是组尾；
    /// 失败／未确认行永远是组尾（各自带自己的时间／状态）。
    private func isTimestampGroupTail(at row: Int, showFail: Bool, showUnconfirmed: Bool) -> Bool {
        if showFail || showUnconfirmed { return true }
        guard row + 1 < messages.count else { return true }
        return !isSameTimestampGroup(messages[row], messages[row + 1])
    }

    /// 该行是否续接上一组（上一条同人且间隔在阈值内）：是则顶部贴紧上一气泡。
    private func continuesTimestampGroup(at row: Int) -> Bool {
        guard row > 0 else { return false }
        return isSameTimestampGroup(messages[row - 1], messages[row])
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if tableView == searchResultsTableView { return searchResults.count }
        // 首拉无数据时出 3 行气泡骨架（不冒充真实消息）；
        // 落定后按真实消息数出行，骨架行不与真实行叠加。
        return showingSkeleton ? skeletonRowCount : messages.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if tableView == searchResultsTableView {
            let cell = tableView.dequeueReusableCell(withIdentifier: "dmSearchResultCell", for: indexPath) as! BearyDMChatSearchResultCell
            let message = searchResults[indexPath.row]
            let isMine = message.senderId != nil && message.senderId == storeAccountId
            let peerName = (peer.displayName?.isEmpty == false) ? peer.displayName! : "对方"
            cell.configure(message: message, isMine: isMine, peerName: peerName, query: searchField.text ?? "")
            return cell
        }
        if showingSkeleton {
            let cell = tableView.dequeueReusableCell(withIdentifier: BearyDMChatSkeletonCell.reuseIdentifier, for: indexPath) as! BearyDMChatSkeletonCell
            // 三行交错对方／本人气泡、条宽错开，不与真实行高差太多。
            cell.configure(isMine: indexPath.row % 2 == 1, widthFraction: [0.55, 0.42, 0.62][indexPath.row % 3])
            return cell
        }
        let cell = tableView.dequeueReusableCell(ofType: BearyDMMessageCell.self, withIdentifier: "dmMessageCell", for: indexPath)
        let message = messages[indexPath.row]
        let isMine = message.senderId != nil && message.senderId == storeAccountId
        // 2026-11-04 乐观发送：仅本人待发行可带失败态；失败时 alert 点按重发该条。
        let showFail = isMine && message.localKey.map { failedSendKeys.contains($0) } == true
        let showUnconfirmed = isMine && message.localKey.map { unconfirmedSendKeys.contains($0) } == true
        let retryKey = message.localKey
        // 状态标（2026-11-29 Li 定，v3 预览；2026-11-30 Li 定：每条本人行都画，
        // 覆盖「只画最后一条」）：失败行永远画（走左侧 failButton 的 alert，
        // 不经状态标）。对方行不画。已读靠 history 的 read 字段（60 秒轮询刷新），
        // 不新加实时通道。
        let status: BearyDMMessageCell.DMStatus
        if !isMine || showFail {
            status = .none
        } else if showUnconfirmed || message.id == nil {
            status = .sending
        } else if message.read == true {
            status = .read
        } else {
            status = .sent
        }
        // 私信时间分组（2026-11-18 Li 定）：组内时间只在组尾出现一次，组内气泡贴紧。
        let showTime = isTimestampGroupTail(at: indexPath.row, showFail: showFail, showUnconfirmed: showUnconfirmed)
        let tightTop = continuesTimestampGroup(at: indexPath.row)
        // 左滑回复：只有服务端行（有 id）能被回复；待发行无 id，不进回复态。
        let quoteName = quoteDisplayName(for: message)
        // 私信发图：待发行的本地图（内存里）随行传给 cell；点图开灯箱
        //（待发走本地图模式，服务端行走 key 模式）。
        let localImage = message.localKey.flatMap { pendingLocalImages[$0] }
        // 私信语音：气泡内播／停与进度（同一时间只播一条，见 toggleVoicePlayback）；
        // 波形采样按行解析（见 voiceSamplesForRow），解析完成即刷新本行。
        let voiceKey = self.voiceKey(for: message)
        let voicePlaying = voicePlayingKey == voiceKey
        let voiceProgress = voicePlaying ? voicePlaybackProgress() : 0
        let hasVoiceRow = message.audioKey != nil || message.audioDuration != nil
        cell.configure(message: message, isMine: isMine, showFail: showFail, showUnconfirmed: showUnconfirmed, showTime: showTime, tightTop: tightTop, quoteName: quoteName, status: status, localImage: localImage, onImageTap: (message.imageKey == nil && localImage == nil) ? nil : { [weak self] in
            self?.openImageViewer(for: message, localImage: localImage)
        }, onRetry: showFail ? { [weak self] in
            guard let key = retryKey else { return }
            self?.retrySend(key: key)
        } : nil, onSwipeReply: message.id == nil ? nil : { [weak self] in
            self?.beginReply(to: message)
        }, voicePlaying: voicePlaying, voiceProgress: voiceProgress, onVoiceTap: hasVoiceRow ? { [weak self] in
            self?.toggleVoicePlayback(for: message)
        } : nil)
        if hasVoiceRow {
            let cacheKey = message.audioKey ?? message.localKey ?? ""
            cell.setVoiceSamples(voiceSamplesCache[cacheKey] ?? Self.voicePlaceholderSamples)
            voiceSamplesForRow(message) { [weak self] resolved in
                guard let self = self else { return }
                guard let row = self.messages.firstIndex(where: { self.voiceKey(for: $0) == voiceKey }),
                      let visibleCell = self.tableView.cellForRow(at: IndexPath(row: row, section: 0)) as? BearyDMMessageCell else { return }
                visibleCell.setVoiceSamples(resolved)
            }
        }
        return cell
    }

    // 审计第 19 项：新行首次出现只做透明度过渡（0.22s，减动效直设终值）；
    // 已播过的行再次出现（滚动回 / reloadData 更新）只复位 alpha，不重播。
    // 翻旧消息前插的行同样按 id 键：旧行不重播，只有真正新露出的旧消息行淡入。
    // 复用 cell 的 alpha 必须显式复位，否则上行动画中途的 cell 会带着半透明进新行。
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard tableView == self.tableView else { return }
        guard indexPath.row < messages.count else { return }
        let message = messages[indexPath.row]
        // 2026-11-04 乐观发送：待发行无服务端 id，凭本地键记已播（发送时已预记，
        // 入场动效归 animateLastMineRow，不走这里的通用淡入）。
        let key = message.localKey.map { "msg-pending-\($0)" } ?? message.id.map { "msg-\($0)" } ?? "msg-noid-\(message.senderId ?? -1)-\(message.createdAt ?? 0)-\(message.body ?? "")"
        if fadedRowKeys.contains(key) {
            cell.alpha = 1
            return
        }
        fadedRowKeys.insert(key)
        guard BearyMotion.animated(true) else {
            cell.alpha = 1
            return
        }
        cell.alpha = 0
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
            cell.alpha = 1
        })
    }

    // 长按菜单：复制本条消息；对方消息行另附举报／拉黑（对方无公开日记时也能举报／拉黑）。
    // 自己的消息行只有复制。拉黑成功后离场（本页 modal 全屏 present，走 dismiss）。
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard tableView == self.tableView else { return nil }
        guard indexPath.row < messages.count else { return nil }
        let message = messages[indexPath.row]
        let body = message.body ?? ""
        let peerId = peer.id
        let isPeerMessage = peerId != nil && message.senderId == peerId
        guard !body.isEmpty || isPeerMessage else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var children: [UIAction] = []
            // 长按菜单加「回复」：走与左滑同一 beginReply 路径；只有服务端行
            // （有 id）能被回复，待发行无 id，不进回复态（与左滑同口径）。
            if message.id != nil {
                let reply = UIAction(title: NSLocalizedString("dm.reply.action", comment: "")) { [weak self] _ in
                    self?.beginReply(to: message)
                }
                children.append(reply)
            }
            if !body.isEmpty {
                let copy = UIAction(title: "复制") { [weak self] _ in
                    UIPasteboard.general.string = body
                    guard let self = self else { return }
                    BearyToast.show(in: self.view, message: "已复制")
                }
                children.append(copy)
            }
            if isPeerMessage, let pid = peerId {
                let report = UIAction(title: "举报") { [weak self] _ in
                    guard let self = self else { return }
                    BearyReportFlow.presentUser(from: self, userId: pid, userName: self.peer.displayName)
                }
                children.append(report)
                let block = UIAction(title: "拉黑", attributes: [.destructive]) { [weak self] _ in
                    guard let self = self else { return }
                    BearyBlockFlow.block(from: self, userId: pid, userName: self.peer.displayName) { [weak self] success in
                        guard success else { return }
                        self?.dismiss(animated: true)
                    }
                }
                children.append(block)
            }
            return UIMenu(title: "", children: children)
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard tableView == searchResultsTableView, indexPath.row < searchResults.count else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        jumpToSearchResult(searchResults[indexPath.row])
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // 搜索结果表不走聊天页的新消息 pill／翻旧逻辑。
        guard scrollView == tableView else { return }
        updateCustomPullIndicator()
        // 回到底部附近即收起“新消息”pill（程序化跟随到底同样收起）。
        if isNearBottom() {
            setNewMessagePillVisible(false)
            // 手动滚到底：最新消息已在眼前，标已读（首拉未完成前不标，
            // 免本地旧内容先把服务端未读清掉）。
            if !firstLoadPending {
                markReadIfNeeded()
            }
        }
        // 翻旧失败浮标只在顶部附近有意义：滑离顶部即收起，回到顶部滚动本身即重试。
        if olderLoadFailed && scrollView.contentOffset.y > 120 {
            setOlderLoadingState(loading: false, failed: false)
        }
        // 仅用户手势滚动到顶部附近且还有 older 时翻页：程序化滚动（首拉后
        // 回到底部、reloadData 布局抖动）不得触发，否则首屏会连翻 older。
        // 自定义下拉头也在顶部，阈值取 120，与下拉手势不打架；
        // 最新页在途时 loadOlder 不并发（loadOlder 的 latestLoading 守卫），
        // 翻旧在途时滚动不再重复触发（loadOlder 的 olderLoading 守卫）。
        guard scrollView.isDragging || scrollView.isDecelerating else { return }
        if scrollView.contentOffset.y < 120 {
            loadOlder()
        }
    }

    /// 自定义下拉指示器跟随：手指行程（pan 手势自顶部锚点起算）× 0.48 阻尼、
    /// 上限 116；指示高 ≥67.2 时转满一圈（= 触发行程 140pt × 0.48）。
    /// 指示器是表内子视图：屏内底边固定为指示高，顶边随表回弹裁剪。
    /// 锚点一次拖动只锁一次：中途不再凭 offset/inset 阈值清掉——顶栏显隐
    /// 改 contentInset.top 或重载顶 offset，都会把阈值顶到手指下面，旧口径
    /// 一清锚点 fingerRaw 即归零、指示高塌掉，图标还没触发就缩回去。
    /// 锚点只在拖动结束清（scrollViewDidEndDragging 与下方 !isDragging 分支）。
    private func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !tableView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(tableView.contentOffset.y + tableView.contentInset.top))
        let panTranslation = tableView.panGestureRecognizer.translation(in: tableView).y
        if tableView.contentOffset.y <= -tableView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: tableView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    /// 自定义下拉刷新进入：指示固定 84 高 + 转圈，回包到即收回
    /// （无 0.5 秒最低展示）。下拉刷新拉的是最新页（loadLatest），
    /// 不是翻旧消息——翻旧仍走顶部附近滚动触发的 loadOlder，方向与口径不变。
    /// loadLatest() 回包终点调 endCustomPullRefresh 收回；在途时
    /// loadLatest() 直接排队不收回——在途那次结束时收回并补跑，不丢刷新。
    private func beginCustomPullRefresh() {
        if isCustomPullRefreshing || (firstLoadPending && latestLoading) {
            return
        }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        tableView.setContentOffset(tableView.contentOffset, animated: false)
        let pullIn = {
            self.tableView.contentInset.top = 84 // beary-lint: allow
            self.tableView.scrollIndicatorInsets.top = 84
            self.tableView.contentOffset = CGPoint(x: 0, y: -84)
            self.pullView.frame = CGRect(x: 0, y: -84, width: self.tableView.bounds.width, height: 84)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        loadLatest()
    }

    private func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回 0 顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到 0（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !self.tableView.isDragging
            && self.tableView.contentOffset.y <= -84 + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            tableView.setContentOffset(tableView.contentOffset, animated: false)
        }
        let pullOut = {
            self.tableView.contentInset.top = 0
            self.tableView.scrollIndicatorInsets.top = 0
            if stillAtPullPosition {
                self.tableView.contentOffset = CGPoint(x: 0, y: 0)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.tableView.bounds.width, height: 116)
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

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && !(firstLoadPending && latestLoading) {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的 loadLatest() 不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }
}

// MARK: - 消息 Cell（左右气泡 + 时间；无自绘图形）

/// 气泡蒙版跟随自身布局（fix/dm-bubble-stale-mask）：蒙版由视图自己的
/// layoutSubviews 按当前 bounds 重建，不再由 cell 集中刷新——configure 只改
/// cornerRadii，复用／原地刷新后 bounds 变宽也不留旧窄蒙版切文字。
/// fix/dm-bubble-corners：只靠 layoutSubviews 同步蒙版不可靠——角一变只靠
/// setNeedsLayout 排一遍布局，而那遍可能在 bounds 仍为零时跑（零尺寸 guard
/// 再把 path 清掉），之后又没有一遍带实尺寸的 layoutSubviews 在渲染前重跑；
/// 实测 14 个小角全是 12pt fallback（截图测试 r25）。改为在每个输入变化点
/// 都同步重建：角变了立即重建、尺寸变了立即重建，layoutSubviews 只当兜底；
/// 零尺寸时不碰旧 path，不清掉已建好的蒙版。
private final class BearyBubbleView: UIView {
    private let maskLayer = CAShapeLayer()
    var cornerRadii: (topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) = (BearyCorners.single, BearyCorners.single, BearyCorners.single, BearyCorners.single) {
        didSet { setNeedsLayout(); updateMask() }
    }

    /// 尺寸一变就同步重建蒙版，不等布局遍——栈按 Auto Layout 摆 frame 时
    /// bounds 照样走这个 setter，蒙版跟得上每一次尺寸变化。
    override var bounds: CGRect {
        didSet {
            guard bounds.size != oldValue.size else { return }
            updateMask()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.mask = maskLayer
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        layer.mask = maskLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateMask()
    }

    /// 按当前角＋当前尺寸重建蒙版；零尺寸时不碰旧 path——零尺寸的一遍不能
    /// 把已建好的蒙版清掉（清掉后未必有下一遍在渲染前重建）。
    private func updateMask() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        maskLayer.frame = bounds
        maskLayer.path = BearyDMMessageCell.roundedRectPath(in: bounds, topLeft: cornerRadii.topLeft, topRight: cornerRadii.topRight, bottomLeft: cornerRadii.bottomLeft, bottomRight: cornerRadii.bottomRight).cgPath
    }
}

/// 私信发图同法：图片视图与文字气泡是同一蒙版过期问题，蒙版同样由自身布局重建。
/// fix/dm-bubble-corners：与 BearyBubbleView 同款修法（见上），角变／尺寸变
/// 时立即重建，零尺寸不碰旧 path。
private final class BearyMaskedImageView: UIImageView {
    private let maskLayer = CAShapeLayer()
    var cornerRadii: (topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) = (BearyCorners.single, BearyCorners.single, BearyCorners.single, BearyCorners.single) {
        didSet { setNeedsLayout(); updateMask() }
    }

    /// 尺寸一变就同步重建蒙版，不等布局遍（同 BearyBubbleView）。
    override var bounds: CGRect {
        didSet {
            guard bounds.size != oldValue.size else { return }
            updateMask()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.mask = maskLayer
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        layer.mask = maskLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateMask()
    }

    /// 按当前角＋当前尺寸重建蒙版；零尺寸时不碰旧 path（同 BearyBubbleView）。
    private func updateMask() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        maskLayer.frame = bounds
        maskLayer.path = BearyDMMessageCell.roundedRectPath(in: bounds, topLeft: cornerRadii.topLeft, topRight: cornerRadii.topRight, bottomLeft: cornerRadii.bottomLeft, bottomRight: cornerRadii.bottomRight).cgPath
    }
}

private final class BearyDMMessageCell: UITableViewCell {

    private let mineStack = UIStackView()
    private let theirsStack = UIStackView()
    private let mineBubble = BearyBubbleView()
    private let theirsBubble = BearyBubbleView()
    private let mineTextLabel = UILabel()
    private let theirsTextLabel = UILabel()
    private let mineTimeLabel = UILabel()
    private let theirsTimeLabel = UILabel()
    // 私信发图（2026-11-29）：图片视图进栈（引用块之下、文字气泡之上），
    // 无图时隐藏、栈自动不占位；纯图片行把文字气泡一并藏起（见 configure）。
    // 宽 240 封顶、按原图比例定高（上限 320，超高按 aspectFill 裁剪）；
    // 圆角与文字气泡同 single，连发贴紧角走同一蒙版（见 BearyMaskedImageView）。
    private let mineImageView = BearyMaskedImageView(frame: .zero)
    private let theirsImageView = BearyMaskedImageView(frame: .zero)
    private var mineImageAspectConstraint: NSLayoutConstraint?
    private var theirsImageAspectConstraint: NSLayoutConstraint?
    // 私信语音（2026-12-02）：气泡内置语音行（播放钮＋波形＋时长），有语音
    // 才显、无语音藏起；文字标签与语音行互斥（见 configure）。
    private let mineVoiceView = UIView()
    private let theirsVoiceView = UIView()
    private let mineVoicePlayButton = UIButton(type: .system)
    private let theirsVoicePlayButton = UIButton(type: .system)
    private let mineVoiceWaveformView = BearyVoiceWaveformView()
    private let theirsVoiceWaveformView = BearyVoiceWaveformView()
    private let mineVoiceDurationLabel = UILabel()
    private let theirsVoiceDurationLabel = UILabel()
    private var voiceMessageKey: String?
    private var onVoiceTap: (() -> Void)?
    /// 图片宽／高上限（见上）。宽约束与高上限建一次常驻；宽高比约束按条重建
    ///（multiplier 建后不可改），无图时停用。
    private static let imageDisplayWidth: CGFloat = 240
    private static let imageDisplayMaxHeight: CGFloat = 320
    /// 在途缩略图加载（复用即取消，防错行串图）与当前加载的标识
    ///（localKey／id ＋ imageKey，加载完成时核对）。
    private var imageLoadTask: URLSessionDataTask?
    private var imageLoadKey: String?
    /// 图片点按（灯箱）回调，configure 时按本行有没有图给。
    private var onImageTap: (() -> Void)?
    // 2026-11-04 乐观发送失败态：本人行气泡左侧 alert 图标（官方 icon_alert，
    // 红 tint）。热区 44×44（视觉 16pt 三角 alert），仅失败待发行显示，点按重发该条。
    // 2026-11-29 v3 预览：失败 alert 与其他状态标同位——气泡外左侧、底边与时间行对齐。
    private let failButton = UIButton(type: .system)
    private var onRetry: (() -> Void)?
    // 私信状态标（2026-11-29 Li 定，v3 预览；2026-11-30 Li 定：每条本人行都画，
    // 覆盖「只画最后一条」；失败行例外，走 failButton 的 alert）。时钟=发送中／
    // 未确认，单勾=已送达，双勾=对方已读；对方行不画。图标一律官方包
    //（icon_clock／icon_check），单色灰，已读不换色；位置在气泡外左侧、底边与
    // 时间行底边对齐（与 failButton 同位；非组尾行无时间行，贴气泡底）。
    private let mineStatusView = UIView()
    private let statusIconView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.tintColor = BearyColors.gray
        v.contentMode = .scaleAspectFit
        return v
    }()
    /// 双勾的第二勾：与第一勾重叠 6pt；身后垫一张同图放大 1.2 倍的背景色勾，
    /// 把交叠处第一勾的线条镂空（晕色跟聊天背景走，不写死）。
    private let statusSecondCheckHaloView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.tintColor = BearyColors.bg
        v.contentMode = .scaleAspectFit
        v.transform = CGAffineTransform(scaleX: 1.2, y: 1.2)
        v.isHidden = true
        return v
    }()
    private let statusSecondCheckView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.tintColor = BearyColors.gray
        v.contentMode = .scaleAspectFit
        v.isHidden = true
        return v
    }()
    private var mineStatusWidthConstraint: NSLayoutConstraint!
    // 左滑回复（2026-11-26 Li 定）：气泡上方引用块（名字＋原文摘要，最多两行），
    // 只在带回复的消息行显示；拖动时气泡右侧露出的回复图标（官方 icon_reply）。
    private let mineQuoteView = UIView()
    private let mineQuoteAccent = UIView()
    private let mineQuoteNameLabel = UILabel()
    private let mineQuoteBodyLabel = UILabel()
    private let theirsQuoteView = UIView()
    private let theirsQuoteAccent = UIView()
    private let theirsQuoteNameLabel = UILabel()
    private let theirsQuoteBodyLabel = UILabel()
    private let replyIconView: UIImageView = {
        let v = UIImageView()
        v.image = BearyIconImages.image(named: "icon_reply", pointSize: 20)
        v.tintColor = BearyColors.gray
        v.contentMode = .scaleAspectFit
        v.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        v.isHidden = true
        v.isUserInteractionEnabled = false
        return v
    }()
    /// 左滑回复手势：过 60pt 松手进回复态，不到弹回；跟手上限 80pt。
    private static let swipeReplyThreshold: CGFloat = 60
    private static let swipeMaxOffset: CGFloat = 80
    private var onSwipeReply: (() -> Void)?
    private var swipeBaseBubbleFrame: CGRect = .zero
    private var swipeCrossedThreshold = false
    private var swipeAborted = false
    /// 新一轮 01：本行消息的创建时间（毫秒），供页面分钟边界刷新时重算时间标签。
    private var lastCreatedAtMs: Int?
    /// 私信时间分组（2026-11-18 Li 定）：组内气泡贴紧，改边距只改这四个约束。
    private var mineTopConstraint: NSLayoutConstraint!
    /// 气泡连发圆角（预览 v11）：与前后同发件人消息的贴紧关系，由 configure 按时间分组传入；
    /// configure 按它给气泡换角（见 BearyBubbleView）。
    private var bubbleHasPrevious = false
    private var bubbleHasNext = false
    private var mineBottomConstraint: NSLayoutConstraint!
    private var theirsTopConstraint: NSLayoutConstraint!
    private var theirsBottomConstraint: NSLayoutConstraint!
    /// iPad 宽屏气泡封顶：气泡最宽不超过内容宽 70%，只在宽屏启用；
    /// 窄屏仍只靠 104pt 地板，行为无变化。开关见 layoutSubviews。
    private var mineWidthCap: NSLayoutConstraint!
    private var theirsWidthCap: NSLayoutConstraint!

    /// 私信状态标（2026-11-29 Li 定；2026-11-30 Li 定：每条本人行都画，覆盖
    /// 「只画最后一条」；失败行走 failButton，不经这里）；对方行一律 .none。
    /// sending 含发送中与未确认（视觉合并）。
    enum DMStatus {
        case none, sending, sent, read
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = BearyColors.bg
        selectionStyle = .none

        for (stack, bubble, textLabel, timeLabel, isMine) in [
            (mineStack, mineBubble, mineTextLabel, mineTimeLabel, true),
            (theirsStack, theirsBubble, theirsTextLabel, theirsTimeLabel, false),
        ] as [(UIStackView, UIView, UILabel, UILabel, Bool)] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.spacing = 2
            stack.alignment = isMine ? .trailing : .leading
            bubble.translatesAutoresizingMaskIntoConstraints = false
            bubble.layer.cornerRadius = BearyCorners.single
            bubble.clipsToBounds = true
            bubble.backgroundColor = isMine ? BearyColors.blue : BearyColors.surface2
            textLabel.translatesAutoresizingMaskIntoConstraints = false
            textLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
            textLabel.adjustsFontForContentSizeCategory = true
            textLabel.textColor = isMine ? .white : BearyColors.ink
            textLabel.numberOfLines = 0
            timeLabel.translatesAutoresizingMaskIntoConstraints = false
            timeLabel.font = BearyDynamicType.captionFont()
            timeLabel.adjustsFontForContentSizeCategory = true
            timeLabel.textColor = BearyColors.gray
            bubble.addSubview(textLabel)
            NSLayoutConstraint.activate([
                textLabel.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8),
                textLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 12),
                textLabel.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -12),
                textLabel.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -8),
            ])
            stack.addArrangedSubview(bubble)
            stack.addArrangedSubview(timeLabel)
            contentView.addSubview(stack)
        }
        // 语音行进气泡：播放钮（30 圆）＋波形＋时长；点按整行播／停
        //（播放钮本身不接手势，只作视觉，见 voiceViewTapped）。
        for (bubble, voiceView, playButton, waveformView, durationLabel, isMine) in [
            (mineBubble, mineVoiceView, mineVoicePlayButton, mineVoiceWaveformView, mineVoiceDurationLabel, true),
            (theirsBubble, theirsVoiceView, theirsVoicePlayButton, theirsVoiceWaveformView, theirsVoiceDurationLabel, false),
        ] as [(BearyBubbleView, UIView, UIButton, BearyVoiceWaveformView, UILabel, Bool)] {
            voiceView.translatesAutoresizingMaskIntoConstraints = false
            voiceView.isHidden = true
            voiceView.backgroundColor = .clear
            voiceView.isAccessibilityElement = true
            voiceView.accessibilityLabel = NSLocalizedString("dm.voice.play_a11y", comment: "")
            voiceView.accessibilityTraits = .button
            playButton.translatesAutoresizingMaskIntoConstraints = false
            playButton.backgroundColor = isMine ? BearyColors.bg.withAlphaComponent(0.16) : BearyColors.ink.withAlphaComponent(0.08)
            playButton.layer.cornerRadius = 999
            playButton.tintColor = isMine ? BearyColors.bg : BearyColors.ink
            playButton.isUserInteractionEnabled = false
            playButton.setImage(BearyIconImages.image(named: "icon_play", pointSize: 16), for: .normal)
            waveformView.translatesAutoresizingMaskIntoConstraints = false
            waveformView.playedColor = isMine ? BearyColors.bg : BearyColors.ink
            waveformView.unplayedColor = isMine ? BearyColors.bg.withAlphaComponent(0.4) : BearyColors.ink.withAlphaComponent(0.35)
            durationLabel.translatesAutoresizingMaskIntoConstraints = false
            durationLabel.font = BearyDynamicType.captionFont()
            durationLabel.adjustsFontForContentSizeCategory = true
            durationLabel.textColor = isMine ? BearyColors.bg : BearyColors.ink
            voiceView.addSubview(playButton)
            voiceView.addSubview(waveformView)
            voiceView.addSubview(durationLabel)
            let tap = UITapGestureRecognizer(target: self, action: #selector(voiceViewTapped))
            voiceView.addGestureRecognizer(tap)
            bubble.addSubview(voiceView)
            NSLayoutConstraint.activate([
                voiceView.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 6),
                voiceView.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 8),
                voiceView.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -8),
                voiceView.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -6),
                voiceView.heightAnchor.constraint(equalToConstant: 36),
                voiceView.widthAnchor.constraint(equalToConstant: 176),
                playButton.leadingAnchor.constraint(equalTo: voiceView.leadingAnchor),
                playButton.centerYAnchor.constraint(equalTo: voiceView.centerYAnchor),
                playButton.widthAnchor.constraint(equalToConstant: 30),
                playButton.heightAnchor.constraint(equalToConstant: 30),
                waveformView.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 8),
                waveformView.centerYAnchor.constraint(equalTo: voiceView.centerYAnchor),
                waveformView.heightAnchor.constraint(equalToConstant: 28),
                durationLabel.leadingAnchor.constraint(equalTo: waveformView.trailingAnchor, constant: 8),
                durationLabel.trailingAnchor.constraint(equalTo: voiceView.trailingAnchor),
                durationLabel.centerYAnchor.constraint(equalTo: voiceView.centerYAnchor),
            ])
        }
        // 私信发图图片视图：进栈顶（引用块随后插到 0 位，即引用块之下、
        // 气泡之上）；宽 240 封顶、高上限 320、圆角 single；点按开灯箱、
        // 左滑进回复态（与气泡同手势，见 handleSwipePan）。
        for (stack, imageView) in [(mineStack, mineImageView), (theirsStack, theirsImageView)] as [(UIStackView, UIImageView)] {
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = BearyCorners.single
            imageView.backgroundColor = BearyColors.surface2
            imageView.isHidden = true
            imageView.isUserInteractionEnabled = true
            let tap = UITapGestureRecognizer(target: self, action: #selector(imageTapped))
            imageView.addGestureRecognizer(tap)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSwipePan(_:)))
            pan.delegate = self
            imageView.addGestureRecognizer(pan)
            stack.insertArrangedSubview(imageView, at: 0)
            let width = imageView.widthAnchor.constraint(equalToConstant: Self.imageDisplayWidth)
            width.priority = .defaultHigh
            width.isActive = true
            imageView.heightAnchor.constraint(lessThanOrEqualToConstant: Self.imageDisplayMaxHeight).isActive = true
        }
        // 连发圆角走蒙版（四角可各取不同半径，见 BearyBubbleView）；
        // cornerRadius 仍保留作蒙版未生效前的底色。
        mineTopConstraint = mineStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6)
        mineBottomConstraint = mineStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        theirsTopConstraint = theirsStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6)
        theirsBottomConstraint = theirsStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        NSLayoutConstraint.activate([
            mineTopConstraint, mineBottomConstraint,
            theirsTopConstraint, theirsBottomConstraint,
            mineStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            mineStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 104),
            theirsStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            theirsStack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -104),
        ])
        // iPad 宽屏气泡封顶：长消息气泡最宽为内容宽 70%（1180 宽屏上约 826pt，
        // 原先地板限放出约 1060pt）；初始不启用，由 layoutSubviews 按宽屏判定开关。
        mineWidthCap = mineStack.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.7)
        theirsWidthCap = theirsStack.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.7)
        // 失败 alert（2026-11-29 v3 预览）：官方 icon_alert、红 tint、16pt，
        // 44 热区；图标底边与时间行底边对齐（44 热区中心即时间行底边上 8pt），
        // 贴气泡左侧 8pt。
        failButton.translatesAutoresizingMaskIntoConstraints = false
        failButton.backgroundColor = .clear
        failButton.isHidden = true
        failButton.setImage(BearyIconImages.image(named: "icon_alert", pointSize: 16), for: .normal)
        failButton.tintColor = BearyColors.red
        // 审计四轮 11：失败按钮补无障碍名称（否则 VoiceOver 只读到一个无名按钮）。
        failButton.accessibilityLabel = NSLocalizedString("dm.send_failed_retry_a11y", comment: "")
        failButton.addTarget(self, action: #selector(failTapped), for: .touchUpInside)
        contentView.addSubview(failButton)
        NSLayoutConstraint.activate([
            failButton.widthAnchor.constraint(equalToConstant: 44),
            failButton.heightAnchor.constraint(equalToConstant: 44),
            failButton.trailingAnchor.constraint(equalTo: mineStack.leadingAnchor, constant: -8),
            failButton.centerYAnchor.constraint(equalTo: mineTimeLabel.bottomAnchor, constant: -8),
        ])
        // 状态标（时钟／单勾／双勾）：16pt，气泡外左侧 8pt，垂直居中对齐气泡中心
        // （2026-12-02 Li 定，覆盖 2026-11-29 底部跟时间对齐）；
        // 双勾时第二勾与第一勾重叠 6pt（宽 22pt），平时宽 16pt。
        mineStatusView.translatesAutoresizingMaskIntoConstraints = false
        mineStatusView.isHidden = true
        mineStatusView.isUserInteractionEnabled = false
        // 展示审计 G12-H8：时钟／单勾／双勾无任何无障碍标签，读屏用户只读到正文——
        // 状态标容器本身进读屏，label 按状态在 configure 里同步（失败行走 failButton，不经这里）。
        mineStatusView.isAccessibilityElement = true
        mineStatusView.addSubview(statusIconView)
        mineStatusView.addSubview(statusSecondCheckHaloView)
        mineStatusView.addSubview(statusSecondCheckView)
        contentView.addSubview(mineStatusView)
        mineStatusWidthConstraint = mineStatusView.widthAnchor.constraint(equalToConstant: 16)
        NSLayoutConstraint.activate([
            mineStatusWidthConstraint,
            mineStatusView.heightAnchor.constraint(equalToConstant: 16),
            mineStatusView.trailingAnchor.constraint(equalTo: mineStack.leadingAnchor, constant: -8),
            mineStatusView.centerYAnchor.constraint(equalTo: mineBubble.centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 16),
            statusIconView.heightAnchor.constraint(equalToConstant: 16),
            statusIconView.leadingAnchor.constraint(equalTo: mineStatusView.leadingAnchor),
            statusIconView.topAnchor.constraint(equalTo: mineStatusView.topAnchor),
            statusSecondCheckHaloView.widthAnchor.constraint(equalToConstant: 16),
            statusSecondCheckHaloView.heightAnchor.constraint(equalToConstant: 16),
            statusSecondCheckHaloView.leadingAnchor.constraint(equalTo: statusIconView.trailingAnchor, constant: -10),
            statusSecondCheckHaloView.topAnchor.constraint(equalTo: mineStatusView.topAnchor),
            statusSecondCheckView.widthAnchor.constraint(equalToConstant: 16),
            statusSecondCheckView.heightAnchor.constraint(equalToConstant: 16),
            statusSecondCheckView.leadingAnchor.constraint(equalTo: statusIconView.trailingAnchor, constant: -10),
            statusSecondCheckView.topAnchor.constraint(equalTo: mineStatusView.topAnchor),
        ])
        // 左滑回复引用块：气泡上方一小块（名字＋原文摘要，最多两行），只在带回复的
        // 消息行显示；宽由内容定（栈按最宽子项撑宽），圆角 8（引用卡例外值，
        // 见 BearyCorners）；竖条走 gray（token §3）。与气泡同栈，左滑时整行同移。
        for (stack, quoteView, quoteAccent, nameLabel, bodyLabel, isMine) in [
            (mineStack, mineQuoteView, mineQuoteAccent, mineQuoteNameLabel, mineQuoteBodyLabel, true),
            (theirsStack, theirsQuoteView, theirsQuoteAccent, theirsQuoteNameLabel, theirsQuoteBodyLabel, false),
        ] as [(UIStackView, UIView, UIView, UILabel, UILabel, Bool)] {
            quoteView.translatesAutoresizingMaskIntoConstraints = false
            quoteView.backgroundColor = isMine ? BearyColors.surface2 : BearyColors.surface1
            quoteView.layer.cornerRadius = 8
            quoteView.clipsToBounds = true
            quoteView.isHidden = true
            quoteAccent.translatesAutoresizingMaskIntoConstraints = false
            quoteAccent.backgroundColor = BearyColors.gray
            quoteView.addSubview(quoteAccent)
            nameLabel.translatesAutoresizingMaskIntoConstraints = false
            nameLabel.font = BearyDynamicType.buttonSmallFont()
            nameLabel.adjustsFontForContentSizeCategory = true
            nameLabel.textColor = BearyColors.ink
            quoteView.addSubview(nameLabel)
            bodyLabel.translatesAutoresizingMaskIntoConstraints = false
            bodyLabel.font = BearyDynamicType.secondaryFont()
            bodyLabel.adjustsFontForContentSizeCategory = true
            bodyLabel.textColor = BearyColors.gray
            bodyLabel.numberOfLines = 2
            quoteView.addSubview(bodyLabel)
            stack.insertArrangedSubview(quoteView, at: 0)
            NSLayoutConstraint.activate([
                quoteAccent.leadingAnchor.constraint(equalTo: quoteView.leadingAnchor),
                quoteAccent.topAnchor.constraint(equalTo: quoteView.topAnchor),
                quoteAccent.bottomAnchor.constraint(equalTo: quoteView.bottomAnchor),
                quoteAccent.widthAnchor.constraint(equalToConstant: 3),
                nameLabel.topAnchor.constraint(equalTo: quoteView.topAnchor, constant: 6),
                nameLabel.leadingAnchor.constraint(equalTo: quoteAccent.trailingAnchor, constant: 8),
                nameLabel.trailingAnchor.constraint(equalTo: quoteView.trailingAnchor, constant: -10),
                bodyLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
                bodyLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                bodyLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
                bodyLabel.bottomAnchor.constraint(equalTo: quoteView.bottomAnchor, constant: -6),
            ])
        }
        // 左滑回复图标：平时隐藏，拖动时随气泡右缘出现（见 handleSwipePan）。
        contentView.addSubview(replyIconView)
        // 左滑回复手势：挂在气泡上，只认左滑（见 gestureRecognizerShouldBegin），
        // 与列表竖滑、左边缘右滑返回方向相反，不冲突；长按菜单不受影响。
        for bubble in [mineBubble, theirsBubble] {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSwipePan(_:)))
            pan.delegate = self
            bubble.addGestureRecognizer(pan)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 宽屏开关：只认 iPad 且宽 ≥821（BearyDesktop.isWide，全站 600 居中同口径），
        // iPhone 横屏再宽也不进；窄屏下封顶约束始终不启用，104pt 地板原样生效。
        // 只在状态变化时改，避免布局往复；旋转／分屏时随 bounds 重算。
        let wide = BearyDesktop.isWide(contentView.bounds.width)
        if mineWidthCap.isActive != wide {
            mineWidthCap.isActive = wide
            theirsWidthCap.isActive = wide
        }
    }

    /// 四角可各取不同圆角的圆角矩形路径（气泡连发用；layer.maskedCorners
    /// 只支持单一半径，做不出“贴紧侧小圆角、其余侧 single”的组合）。
    /// 半径各自夹到边长一半以内；零尺寸返回空路径。
    fileprivate static func roundedRectPath(in rect: CGRect, topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) -> UIBezierPath {
        let maxRadius = min(rect.width, rect.height) / 2
        let tl = min(max(topLeft, 0), maxRadius)
        let tr = min(max(topRight, 0), maxRadius)
        let bl = min(max(bottomLeft, 0), maxRadius)
        let br = min(max(bottomRight, 0), maxRadius)
        let minX = rect.minX, minY = rect.minY, maxX = rect.maxX, maxY = rect.maxY
        let path = UIBezierPath()
        path.move(to: CGPoint(x: minX + tl, y: minY))
        path.addLine(to: CGPoint(x: maxX - tr, y: minY))
        path.addArc(withCenter: CGPoint(x: maxX - tr, y: minY + tr), radius: tr, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: maxX, y: maxY - br))
        path.addArc(withCenter: CGPoint(x: maxX - br, y: maxY - br), radius: br, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: minX + bl, y: maxY))
        path.addArc(withCenter: CGPoint(x: minX + bl, y: maxY - bl), radius: bl, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: minX, y: minY + tl))
        path.addArc(withCenter: CGPoint(x: minX + tl, y: minY + tl), radius: tl, startAngle: .pi, endAngle: .pi * 3 / 2, clockwise: true)
        path.close()
        return path
    }

    /// 连发圆角（预览 v11）：贴紧侧的角取小圆角（single 的一半＝6pt），其余角走 single（12pt）。
    /// 自己：单条／首条小右下，中间条右上＋右下都小，末条小右上；对方镜像到左边。
    private func bubbleCornerRadii(isMine: Bool, hasPrevious: Bool, hasNext: Bool) -> (topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) {
        let big = BearyCorners.single
        let small = big / 2
        if isMine {
            if hasPrevious && hasNext { return (big, small, big, small) }
            if hasPrevious { return (big, small, big, big) }
            return (big, big, big, small)
        }
        if hasPrevious && hasNext { return (small, big, small, big) }
        if hasPrevious { return (small, big, big, big) }
        return (big, big, small, big)
    }

    @objc private func failTapped() {
        onRetry?()
    }

    /// 私信发图：点图开灯箱（回调由 configure 按本行有没有图给）。
    @objc private func imageTapped() {
        onImageTap?()
    }

    // MARK: - 左滑回复手势

    /// 只认左滑：横向速度占优且向左；竖滑与右滑不启动——竖滑留给列表滚动，
    /// 右滑留给左边缘返回；两者方向相反，互不抢手势。
    /// UITableViewCell 在新 SDK 下已自带 UIGestureRecognizerDelegate 遵循，
    /// 故此处不重复声明协议、方法改 override（同 BearyDiaryCardCell 口径）。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: contentView)
        return velocity.x < 0 && abs(velocity.x) > abs(velocity.y)
    }

    @objc private func handleSwipePan(_ pan: UIPanGestureRecognizer) {
        guard let bubble = pan.view else { return }
        // 私信发图：图片视图上的左滑同样进回复态（与气泡同栈）。
        let stack: UIStackView
        if bubble === mineBubble || bubble === mineImageView {
            stack = mineStack
        } else if bubble === theirsBubble || bubble === theirsImageView {
            stack = theirsStack
        } else {
            return
        }
        switch pan.state {
        case .began:
            swipeAborted = false
            swipeCrossedThreshold = false
            swipeBaseBubbleFrame = bubble.convert(bubble.bounds, to: contentView)
            replyIconView.isHidden = false
            replyIconView.alpha = 0
            positionSwipeReplyIcon(translationX: 0)
        case .changed:
            guard !swipeAborted else { return }
            let translation = pan.translation(in: contentView)
            // 拖动中竖向占优即取消本次左滑（复位），把手势还给列表滚动。
            if abs(translation.y) > abs(translation.x) {
                swipeAborted = true
                resetSwipePan()
                return
            }
            let dx = min(0, max(-Self.swipeMaxOffset, translation.x))
            stack.transform = CGAffineTransform(translationX: dx, y: 0)
            positionSwipeReplyIcon(translationX: dx)
            replyIconView.alpha = min(1, -dx / 40)
            let scale = 0.8 + 0.2 * min(1, -dx / Self.swipeReplyThreshold)
            replyIconView.transform = CGAffineTransform(scaleX: scale, y: scale)
            if -dx >= Self.swipeReplyThreshold, !swipeCrossedThreshold {
                swipeCrossedThreshold = true
                BearyHaptics.press()
            }
        case .ended:
            guard !swipeAborted else { return }
            let translation = pan.translation(in: contentView)
            let dx = min(0, max(-Self.swipeMaxOffset, translation.x))
            let shouldReply = -dx >= Self.swipeReplyThreshold
            resetSwipePan()
            if shouldReply { onSwipeReply?() }
        case .cancelled, .failed:
            resetSwipePan()
        default:
            break
        }
    }

    /// 回复图标位置：中心贴气泡可视右缘外 20pt，随气泡一起左移；纵向与气泡居中。
    private func positionSwipeReplyIcon(translationX dx: CGFloat) {
        let x = swipeBaseBubbleFrame.maxX + dx + 20
        replyIconView.center = CGPoint(x: x, y: swipeBaseBubbleFrame.midY)
    }

    /// 左滑收尾：气泡弹簧弹回原位、图标淡出（动效 normal 0.26s／阻尼 0.7，
    /// 与拖拽收尾弹簧同 token；减动效开时直切终态）。
    private func resetSwipePan() {
        let stack = mineStack.isHidden ? theirsStack : mineStack
        let duration = BearyMotion.animated(true) ? BearyMotion.normal : 0
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: {
            stack.transform = .identity
            self.replyIconView.alpha = 0
            self.replyIconView.transform = .identity
        }, completion: { _ in
            self.replyIconView.isHidden = true
        })
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // 发送动画中途复用不得把位移/透明残留带给下一条。
        transform = .identity
        alpha = 1
        mineTextLabel.text = nil
        theirsTextLabel.text = nil
        mineTimeLabel.text = nil
        theirsTimeLabel.text = nil
        // 私信时间分组：复用不得把藏时间／贴紧边距带给下一条。
        mineTimeLabel.isHidden = false
        theirsTimeLabel.isHidden = false
        mineTopConstraint.constant = 6
        mineBottomConstraint.constant = -6
        theirsTopConstraint.constant = 6
        theirsBottomConstraint.constant = -6
        // 气泡连发圆角：复用不得把上一行的贴紧角带给下一行。
        bubbleHasPrevious = false
        bubbleHasNext = false
        let resetRadii = (BearyCorners.single, BearyCorners.single, BearyCorners.single, BearyCorners.single)
        mineBubble.cornerRadii = resetRadii
        theirsBubble.cornerRadii = resetRadii
        mineImageView.cornerRadii = resetRadii
        theirsImageView.cornerRadii = resetRadii
        lastCreatedAtMs = nil
        // 失败 alert 与重发闭包不得串行（复用 cell 默认无 alert）。
        failButton.isHidden = true
        onRetry = nil
        // 私信发图：文字气泡的显隐由 configure 按行定（纯图片行藏起），
        // 复用不得把上一行的藏起带给下一行。
        mineBubble.isHidden = false
        theirsBubble.isHidden = false
        // 状态标不得串行（复用 cell 默认无状态标）。
        mineStatusView.isHidden = true
        statusSecondCheckHaloView.isHidden = true
        statusSecondCheckView.isHidden = true
        // 左滑回复：复用不得把滑动位移／引用块／回复图标带给下一行。
        mineStack.transform = .identity
        theirsStack.transform = .identity
        replyIconView.isHidden = true
        replyIconView.alpha = 0
        replyIconView.transform = .identity
        onSwipeReply = nil
        swipeAborted = false
        swipeCrossedThreshold = false
        mineQuoteView.isHidden = true
        theirsQuoteView.isHidden = true
        mineQuoteNameLabel.text = nil
        mineQuoteBodyLabel.text = nil
        theirsQuoteNameLabel.text = nil
        theirsQuoteBodyLabel.text = nil
        // 私信发图：复用即取消在途缩略图加载（防错行串图），图片与回调清掉；
        // 宽高比约束由 configure 按新行重建，这里只停用、不删引用。
        imageLoadTask?.cancel()
        imageLoadTask = nil
        imageLoadKey = nil
        mineImageView.image = nil
        theirsImageView.image = nil
        mineImageView.isHidden = true
        theirsImageView.isHidden = true
        mineImageAspectConstraint?.isActive = false
        theirsImageAspectConstraint?.isActive = false
        onImageTap = nil
    }


    /// 相对时间（建行与分钟刷新共用；2026-11-30 Li 定：「· 未确认」后缀已删，
    /// 时钟图标即表达未确认，时间行只留相对时间）。
    private func formattedTimeText(ms: Int?) -> String {
        return BearyVisibilityText.relativeTimeText(ms: ms)
    }

    /// 新一轮 01：只刷新本行的时间标签（页面分钟边界定时器调），不触正文/动效。
    func refreshTimeLabel() {
        guard let ms = lastCreatedAtMs else { return }
        let text = formattedTimeText(ms: ms)
        if mineStack.isHidden {
            theirsTimeLabel.text = text
        } else {
            mineTimeLabel.text = text
        }
    }

    func configure(message: BearyAPI.DMMessage, isMine: Bool, showFail: Bool = false, showUnconfirmed: Bool = false, showTime: Bool = true, tightTop: Bool = false, quoteName: String? = nil, status: DMStatus = .none, localImage: UIImage? = nil, onImageTap: (() -> Void)? = nil, onRetry: (() -> Void)? = nil, onSwipeReply: (() -> Void)? = nil, voicePlaying: Bool = false, voiceProgress: CGFloat = 0, onVoiceTap: (() -> Void)? = nil) {
        mineStack.isHidden = !isMine
        theirsStack.isHidden = isMine
        // 私信时间分组（2026-11-18 Li 定）：非组尾行藏时间、底边贴紧下一气泡；
        // 续接组的行顶边贴紧上一气泡。组内气泡间距 2+2=4pt，组间仍 6+6=12pt。
        // 失败／未确认行由调用方恒传 showTime=true，各自带自己的时间／状态。
        let topPadding: CGFloat = tightTop ? 2 : 6
        let bottomPadding: CGFloat = showTime ? 6 : 2
        mineTopConstraint.constant = topPadding
        mineBottomConstraint.constant = -bottomPadding
        theirsTopConstraint.constant = topPadding
        theirsBottomConstraint.constant = -bottomPadding
        mineTimeLabel.isHidden = !showTime
        theirsTimeLabel.isHidden = !showTime
        // 气泡连发圆角（预览 v11）：贴紧关系复用时间分组（tightTop＝续接上一条，
        // showTime＝组尾即无下一条），与时间显示同一口径，不另算分组。
        bubbleHasPrevious = tightTop
        bubbleHasNext = !showTime
        // 蒙版跟随自身：这里只换角，BearyBubbleView／BearyMaskedImageView
        // 在角变／尺寸变时立即重建蒙版（layoutSubviews 只当兜底）。
        mineBubble.cornerRadii = bubbleCornerRadii(isMine: true, hasPrevious: bubbleHasPrevious, hasNext: bubbleHasNext)
        theirsBubble.cornerRadii = bubbleCornerRadii(isMine: false, hasPrevious: bubbleHasPrevious, hasNext: bubbleHasNext)
        mineImageView.cornerRadii = mineBubble.cornerRadii
        theirsImageView.cornerRadii = theirsBubble.cornerRadii
        // 失败 alert 只挂本人行；对方行、成功行一律不画。
        failButton.isHidden = !(isMine && showFail)
        // 审计四轮 11：失败态变化时同步更新无障碍说明（复用 cell 不得串行）。
        failButton.accessibilityLabel = (isMine && showFail) ? NSLocalizedString("dm.send_failed_retry_a11y", comment: "") : nil
        self.onRetry = onRetry
        // 状态标（2026-11-29 Li 定，v3 预览；2026-11-30 Li 定：每条本人行都画；
        // 2026-12-02 Li 定：垂直居中对齐气泡中心，覆盖底部跟时间对齐）：
        // 本人行、气泡外左侧，垂直居中；
        // 失败行走左侧 failButton，这里不重复画；对方行不画。
        // 时钟=发送中／未确认，单勾=已送达，双勾=对方已读（第二勾重叠＋背景色晕镂空）。
        let showStatus = isMine && status != .none
        mineStatusView.isHidden = !showStatus
        // 展示审计 G12-H8：状态标 label 与图标同步换（复用 cell 不得串行）；隐藏时清掉。
        mineStatusView.accessibilityLabel = {
            switch status {
            case .sending: return NSLocalizedString("dm.status.sending", comment: "")
            case .sent: return NSLocalizedString("dm.status.sent", comment: "")
            case .read: return NSLocalizedString("dm.status.read", comment: "")
            case .none: return nil
            }
        }()
        if showStatus {
            switch status {
            case .sending:
                statusIconView.image = BearyIconImages.image(named: "icon_clock", pointSize: 16)
                statusSecondCheckHaloView.isHidden = true
                statusSecondCheckView.isHidden = true
                mineStatusWidthConstraint.constant = 16
            case .sent:
                statusIconView.image = BearyIconImages.image(named: "icon_check", pointSize: 16)
                statusSecondCheckHaloView.isHidden = true
                statusSecondCheckView.isHidden = true
                mineStatusWidthConstraint.constant = 16
            case .read:
                statusIconView.image = BearyIconImages.image(named: "icon_check", pointSize: 16)
                statusSecondCheckHaloView.image = BearyIconImages.image(named: "icon_check", pointSize: 16)
                statusSecondCheckView.image = BearyIconImages.image(named: "icon_check", pointSize: 16)
                statusSecondCheckHaloView.isHidden = false
                statusSecondCheckView.isHidden = false
                mineStatusWidthConstraint.constant = 22
            case .none:
                break
            }
        }
        self.onSwipeReply = onSwipeReply
        // 左滑回复引用块：有引用名即显（名字＋原文摘要，最多两行），无引用藏起；
        // 复用 cell 不得把上一行的引用带给下一行（无引用时两项全藏）。
        if let quoteName, let replyBody = message.replyBody, !replyBody.isEmpty {
            let quoteView = isMine ? mineQuoteView : theirsQuoteView
            let quoteNameLabel = isMine ? mineQuoteNameLabel : theirsQuoteNameLabel
            let quoteBodyLabel = isMine ? mineQuoteBodyLabel : theirsQuoteBodyLabel
            quoteNameLabel.text = quoteName
            quoteBodyLabel.text = replyBody
            quoteView.isHidden = false
            (isMine ? theirsQuoteView : mineQuoteView).isHidden = true
        } else {
            mineQuoteView.isHidden = true
            theirsQuoteView.isHidden = true
            mineQuoteNameLabel.text = nil
            mineQuoteBodyLabel.text = nil
            theirsQuoteNameLabel.text = nil
            theirsQuoteBodyLabel.text = nil
        }
        let body = message.body ?? ""
        // 私信发图：有图即显图片视图（引用块之下、文字气泡之上），无图藏起
        // 不占位；纯图片行把文字气泡一并藏起（空文字仍占一行高）。
        // 宽高比按服务端 image_w／image_h，缺失时按本地图尺寸、再按 4:3 兜底。
        let hasImage = message.imageKey != nil || localImage != nil
        let imageView = isMine ? mineImageView : theirsImageView
        let otherImageView = isMine ? theirsImageView : mineImageView
        otherImageView.isHidden = true
        otherImageView.image = nil
        (isMine ? mineBubble : theirsBubble).isHidden = hasImage && body.isEmpty
        (isMine ? theirsBubble : mineBubble).isHidden = true
        if hasImage {
            imageView.isHidden = false
            let ratio: CGFloat = {
                if let w = message.imageW, w > 0, let h = message.imageH, h > 0 {
                    return CGFloat(h) / CGFloat(w)
                }
                if let localImage, localImage.size.width > 0, localImage.size.height > 0 {
                    return localImage.size.height / localImage.size.width
                }
                return 3.0 / 4.0
            }()
            if isMine {
                mineImageAspectConstraint?.isActive = false
                mineImageAspectConstraint = imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor, multiplier: ratio)
                mineImageAspectConstraint?.priority = .defaultHigh
                mineImageAspectConstraint?.isActive = true
            } else {
                theirsImageAspectConstraint?.isActive = false
                theirsImageAspectConstraint = imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor, multiplier: ratio)
                theirsImageAspectConstraint?.priority = .defaultHigh
                theirsImageAspectConstraint?.isActive = true
            }
            loadImage(for: message, localImage: localImage, into: imageView)
        } else {
            imageView.isHidden = true
            imageView.image = nil
            if isMine {
                mineImageAspectConstraint?.isActive = false
            } else {
                theirsImageAspectConstraint?.isActive = false
            }
        }
        self.onImageTap = hasImage ? onImageTap : nil
        // 私信语音：有语音即显气泡内置语音行、藏文字标签（空文字仍占一行高，
        // 故文字标签须显式藏起）；无语音藏起语音行、走原文字路。
        // 复用 cell 不得把上一行的语音带给下一行（无语音时两项全藏）。
        let hasVoice = message.audioKey != nil || message.audioDuration != nil
        let voiceView = isMine ? mineVoiceView : theirsVoiceView
        let otherVoiceView = isMine ? theirsVoiceView : mineVoiceView
        otherVoiceView.isHidden = true
        voiceView.isHidden = !hasVoice
        (isMine ? mineTextLabel : theirsTextLabel).isHidden = hasVoice
        if hasVoice {
            let durationLabel = isMine ? mineVoiceDurationLabel : theirsVoiceDurationLabel
            durationLabel.text = BearyVoiceSamples.durationText(seconds: message.audioDuration ?? 0)
            self.voiceMessageKey = message.localKey ?? (message.id.map { "id-\($0)" })
            self.onVoiceTap = onVoiceTap
            setVoicePlaying(voicePlaying, progress: voiceProgress)
        } else {
            self.voiceMessageKey = nil
            self.onVoiceTap = nil
        }
        // 气泡时间口径与通知行一致（相对时间：刚刚/X 分钟前/X 小时前/X 天前；2026-11-11 定版带空格，取代 2026-11-05 无空格口径）。
        lastCreatedAtMs = message.createdAt
        if isMine {
            mineTextLabel.text = body
            mineTimeLabel.text = formattedTimeText(ms: message.createdAt)
        } else {
            theirsTextLabel.text = body
            theirsTimeLabel.text = formattedTimeText(ms: message.createdAt)
        }
    }

    /// 语音播放态：播放钮在播／停图标互换、波形按进度着色（见 BearyVoiceWaveformView）。
    func setVoicePlaying(_ playing: Bool, progress: CGFloat) {
        let isMine = !mineStack.isHidden
        let playButton = isMine ? mineVoicePlayButton : theirsVoicePlayButton
        let waveformView = isMine ? mineVoiceWaveformView : theirsVoiceWaveformView
        playButton.setImage(BearyIconImages.image(named: playing ? "icon_pause" : "icon_play", pointSize: 16), for: .normal)
        waveformView.progress = progress
    }

    /// 语音波形采样（解析完成即刷新本行；复用时旧采样不串行，见 configure）。
    func setVoiceSamples(_ samples: [CGFloat]) {
        mineVoiceWaveformView.samples = samples
        theirsVoiceWaveformView.samples = samples
    }

    /// 在播行刷新：是本行即按在播态更新图标与进度，否则复位为停态、进度 0。
    func refreshVoicePlaybackState(playingKey: String?, progress: CGFloat) {
        guard voiceMessageKey != nil else { return }
        if voiceMessageKey == playingKey {
            setVoicePlaying(true, progress: progress)
        } else {
            setVoicePlaying(false, progress: 0)
        }
    }

    @objc private func voiceViewTapped() {
        onVoiceTap?()
    }

    /// 图片加载：本地图（待发）直接显；否则先走 history 下发的签名缩略图
    ///（24 小时有效，刚拉到即最新），失败（过期／未下发）时回落 key 直链
    ///（服务端 DM 双方判定，签名过期也不影响）。加载按 localKey／id ＋
    /// imageKey 核对，复用／换行时旧回包不写回。
    private func loadImage(for message: BearyAPI.DMMessage, localImage: UIImage?, into imageView: UIImageView) {
        imageLoadTask?.cancel()
        imageLoadTask = nil
        if let localImage {
            imageView.image = localImage
            imageLoadKey = nil
            return
        }
        guard let key = message.imageKey, !key.isEmpty else {
            imageView.image = nil
            imageLoadKey = nil
            return
        }
        let loadKey = (message.localKey ?? "") + "|" + (message.id.map(String.init) ?? "") + "|" + key
        imageLoadKey = loadKey
        let signedURL: URL? = {
            guard let thumb = message.thumbUrl, !thumb.isEmpty else { return nil }
            return URL(string: thumb)
        }()
        let keyURL = BearyImageURLs.imageURL(key: key, thumb: true)
        let width = Self.imageDisplayWidth * UIScreen.main.scale
        var load: ((URL?, URL?) -> Void)?
        load = { [weak self] url, fallback in
            guard let self = self else { return }
            guard self.imageLoadKey == loadKey else { return }
            guard let url = url else {
                if let fallback = fallback { load?(fallback, nil) }
                return
            }
            self.imageLoadTask = BearyImageLoader.shared.load(url: url, downsampleToWidth: width) { [weak self] img in
                guard let self = self else { return }
                guard self.imageLoadKey == loadKey else { return }
                if let img = img {
                    imageView.image = img
                } else if let fallback = fallback {
                    load?(fallback, nil)
                }
            }
        }
        load?(signedURL ?? keyURL, signedURL == nil ? nil : keyURL)
    }
}

// MARK: - 搜索结果 Cell（发送者＋日期一行，关键词附近片段一行；点按跳回原消息）

private final class BearyDMChatSearchResultCell: UITableViewCell {

    private let titleLabel = UILabel()
    private let snippetLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = BearyColors.bg
        selectionStyle = .default

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        contentView.addSubview(titleLabel)

        snippetLabel.translatesAutoresizingMaskIntoConstraints = false
        snippetLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        snippetLabel.adjustsFontForContentSizeCategory = true
        snippetLabel.textColor = BearyColors.ink
        snippetLabel.numberOfLines = 2
        contentView.addSubview(snippetLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            snippetLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            snippetLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            snippetLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            snippetLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        titleLabel.text = nil
        snippetLabel.text = nil
    }

    func configure(message: BearyAPI.DMMessage, isMine: Bool, peerName: String, query: String) {
        let sender = isMine ? "我" : peerName
        if let ms = message.createdAt {
            titleLabel.text = "\(sender) · \(BearyText.timeString(ms: ms))"
        } else {
            titleLabel.text = sender
        }
        snippetLabel.text = BearyDMStoreCore.searchSnippet(body: message.body ?? "", query: query)
    }
}

/// 语音波形条（2026-12-02）：按采样画竖条，播过部分与未播部分两色；
/// 采样多于能画的条数时按桶取峰值（录音 60 秒约 600 个点也照画）。
private final class BearyVoiceWaveformView: UIView {
    var samples: [CGFloat] = [] { didSet { setNeedsDisplay() } }
    var progress: CGFloat = 0 { didSet { setNeedsDisplay() } }
    var playedColor: UIColor = .label
    var unplayedColor: UIColor = .label
    private static let barWidth: CGFloat = 3
    private static let barGap: CGFloat = 2

    override func draw(_ rect: CGRect) {
        guard !samples.isEmpty, rect.width > 0, rect.height > 0 else { return }
        let step = Self.barWidth + Self.barGap
        let count = max(1, Int(rect.width / step))
        let bucket = max(1, samples.count / count)
        for i in 0..<count {
            let start = i * bucket
            guard start < samples.count else { break }
            let end = min(samples.count, start + bucket)
            var peak: CGFloat = 0
            for j in start..<end { peak = max(peak, samples[j]) }
            let height = max(2, peak * rect.height)
            let bar = UIBezierPath(roundedRect: CGRect(x: CGFloat(i) * step, y: (rect.height - height) / 2, width: Self.barWidth, height: height), cornerRadius: Self.barWidth / 2)
            (CGFloat(i) / CGFloat(count) <= progress ? playedColor : unplayedColor).setFill()
            bar.fill()
        }
    }
}

/// 语音采样（2026-12-02）：音频文件读峰值（每桶取最大绝对值，放大 1.6 倍
/// 免得小声录音画成一条线）；录音电平 dB 转 0...1。
private enum BearyVoiceSamples {
    static func durationText(seconds: Int) -> String {
        "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    static func level(fromPower power: Float) -> CGFloat {
        if power <= -160 { return 0.05 }
        let value = pow(10, power / 20)
        return CGFloat(max(0.05, min(1, value)))
    }

    static func peaks(from url: URL, count: Int) -> [CGFloat] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let format = file.processingFormat
        guard format.channelCount > 0, file.length > 0 else { return [] }
        let frameCount = AVAudioFrameCount(file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return [] }
        do { try file.read(into: buffer) } catch { return [] }
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        let total = Int(buffer.frameLength)
        guard total > 0 else { return [] }
        var out: [CGFloat] = []
        let perBucket = max(1, total / count)
        for i in 0..<count {
            let start = i * perBucket
            guard start < total else { break }
            let end = min(total, start + perBucket)
            var peak: Float = 0
            for j in start..<end { peak = max(peak, abs(channel[j])) }
            out.append(CGFloat(min(1, peak * 1.6)))
        }
        return out
    }
}

// MARK: - 首载骨架行（气泡占位 + 扫光）

/// 私信聊天首载骨架行：与 BearyDMMessageCell 同几何——气泡左右贴边
/// （对方左 16、本人右 16，另一侧各留 104），上下各留 6；气泡块高 44，
/// 约两行消息高。扫光走站内同款 BearySkeletonShimmerView（1.5s 斜向、
/// 只走 transform、减动效不起扫光）。无文字、不冒充真实消息；只在首拉
/// 无数据时出（有旧消息／下拉刷新／翻旧消息都不出）。
private final class BearyDMChatSkeletonCell: UITableViewCell {

    static let reuseIdentifier = "BearyDMChatSkeletonCell"

    private let bubbleBlock = UIView()
    private lazy var shimmerView = BearySkeletonShimmerView(blocks: [bubbleBlock])
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?
    private var widthConstraint: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg
        // 骨架行不进读屏：无文字内容，VoiceOver 直接跳过（会话行骨架同款）。
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        bubbleBlock.backgroundColor = BearySkeletonShimmerView.baseColor()
        bubbleBlock.layer.cornerRadius = BearyCorners.single
        bubbleBlock.translatesAutoresizingMaskIntoConstraints = false
        shimmerView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bubbleBlock)
        contentView.addSubview(shimmerView)
        let leading = bubbleBlock.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        let trailing = bubbleBlock.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        let width = bubbleBlock.widthAnchor.constraint(equalTo: contentView.widthAnchor, multiplier: 0.55)
        leadingConstraint = leading
        trailingConstraint = trailing
        widthConstraint = width
        NSLayoutConstraint.activate([
            bubbleBlock.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            bubbleBlock.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            bubbleBlock.heightAnchor.constraint(equalToConstant: 44),
            leading,
            width,
            shimmerView.topAnchor.constraint(equalTo: contentView.topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        // 本人行初始不贴右：configure 接管左右锚点；默认对方行（左贴边）。
        trailing.isActive = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// isMine 为 true 时气泡贴右（本人），否则贴左（对方）；widthFraction
    /// 按行错开条宽。复用时旧宽约束先撤再建，不叠加。
    func configure(isMine: Bool, widthFraction: CGFloat) {
        leadingConstraint?.isActive = !isMine
        trailingConstraint?.isActive = isMine
        if let old = widthConstraint {
            old.isActive = false
        }
        let width = bubbleBlock.widthAnchor.constraint(equalTo: contentView.widthAnchor, multiplier: widthFraction)
        width.isActive = true
        widthConstraint = width
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        alpha = 1
        transform = .identity
    }
}
