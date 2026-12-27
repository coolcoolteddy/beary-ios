import UIKit
import Lottie

/// Beary 表情 Lottie 播放封装。
///
/// 播放口径：先从 0 播到 op 一次，再从 loop_start 标记播到 loop_end 标记无限循环。
/// 循环终点是 loop_end 标记，不是 op，首次描线等一次性内容只在首播出现一次。
/// 兜底说明：loop_start 标记缺失时从 0 开始循环，loop_end 标记缺失时循环到 op。
/// 深浅版本按当前 traitCollection 选择，文件以平铺方式放在 Bundle.main 的 Resources 中，
/// 文件名为 key 加 json 后缀，深色版在 key 后加 dark 后缀。
/// 解析失败或取不到 JSON 时回退到 PNG 静态图，不抛错，不中断调用方布局。
/// 减动效开启时一律只显示循环段末帧（完成帧），不自动播放，play 调用同样只停在完成帧。
/// 天气覆盖层（pausesForPowerState）另跟系统省电状态：低电量模式或 thermalState
/// serious/critical 时停在同一静态帧、恢复后自动续播；不提示、不自建监测，只听系统
/// 通知。减动效优先于省电恢复；表情等其余调用方不传该开关，行为不变。
/// 主题切换（同一表情）：只换深浅版本，保留帧位置、循环阶段和播放状态，不重播开场；
/// 延迟加载尚未触发时只换静态回退图、不提前解析（见 traitCollectionDidChange）。
/// 完成帧取 CachedEmote.staticFrame：恒落在 [0, op) 半开区间内，永不等于 op（见该属性注释）。
/// 首次解析（LottieAnimation.filepath + markers 解码）不在视图创建调用链上同步做：
/// 未命中缓存时先挂 PNG 占位，后台线程解析、回主线程挂接；缓存命中仍同步挂接（只建视图，不解析）。
/// 颜色与玻璃效果均不由本文件决定，颜色走调用方约束与 BearyColors。
public final class BearyEmoteView: UIView {

    public let emoteKey: String

    /// 非表情 Lottie 的回退图覆盖（天气选择器用）：设置后 showFallback 用它而非表情包 lookup。
    /// 须在 loadEmote 之前生效，故经带 fallbackImage 的指定构造器传入；表情调用方不传，行为不变。
    public var fallbackImageOverride: UIImage?

    private var isPlaying: Bool
    /// 是否正在播放（供 chip 复用时判断：同 key 已在播时不再重播，避免每次
    /// 渲染都从 0 帧重画描线；停播态仍需 play() 恢复，见 BearyEmoteChipView.render）。
    var isPlayingNow: Bool { isPlaying }
    /// 开场是否已播完一次（0→op 完成）：同一份内容只播一次开场；切 tab、
    /// 滚出再回来走恢复，不重播。teardownContent 时清零，换内容时新内容
    /// 重新首播；主题切换由 traitCollectionDidChange 在 teardown 后恢复该值，
    /// 只换深浅版本、不重播；主动重播 replayFromStart() 也清零。
    private var introPlayed: Bool = false
    /// stop() 捕获的暂停帧：Lottie stop() 后不保证停在当前帧（同文件
    /// showStaticFrame 在 stop 后特意补帧即是证据），故 stop 时先记帧，
    /// 恢复时以它为准，不以 stop 后的 currentFrame 为准。
    private var pausedFrame: CGFloat?
    /// 静态帧持有态：showStaticFrame() 置真，play()/stop() 清掉；attach 时若为真，
    /// 未播放的视图停在循环段末帧而非 0 帧（0 帧是首播描线起点，未完成态）。
    private var heldStaticFrame: Bool = false
    /// 天气覆盖层专用：跟系统低电量模式 / thermalState 停静态帧（见类头）。
    /// 构造时定死，表情等其余调用方为 false、完全不走省电分支。
    private let pausesForPowerState: Bool
    /// 省电停帧持有态：本想播、被系统省电状态按住。isPlaying 此时为 false，
    /// 恢复通知凭此续播；stop()/showStaticFrame()/离屏回收清掉，调用方停播后
    /// 不会被恢复通知擅自重播。减动效开启时不置此态（减动效优先）。
    private var powerPaused: Bool = false
    private var playbackGeneration: Int = 0
    /// ①专用加载代次：只在 teardownContent（即每次 loadEmote / 主题切换）时递增，
    /// stop()/startPlayback() 不动它——后台解析完成时凭它判断视图是否仍在等同一批内容。
    /// 用 playbackGeneration 会误杀：stop() 也递增它，加载中 stop 后再 play 将永远等不到挂接。
    private var loadGeneration: Int = 0
    private var animationView: LottieAnimationView?
    private var fallbackImageView: UIImageView?
    private var currentEmote: CachedEmote?
    /// 审计 29 项：本视图当前挂接的缓存 key 与渲染成本记账。attach 时记入
    /// liveHolderCountByKey / liveRenderCostBytes，teardown / deinit 时释放；
    /// 幂等（已释放时两项均为 nil / 0），重复 teardown 不会把总数扣成负数。
    private var attachedCacheKey: String?
    private var attachedRenderCost: Int = 0
    /// 主题跟随：本视图当前已挂内容的深浅版本（attach / showFallback 时记入，
    /// teardown 时清空）。trait 通知投递不可靠时（离窗期间切换、复用池内创建、
    /// previous 为 nil），didMoveToWindow 凭它与当前 trait 比对补刷。
    private var attachedDark: Bool?
    /// 审计 29 项：离屏渲染被回收后、尚未回窗重载的标记（见 reclaimOffscreenRender）。
    /// 回窗时由 didMoveToWindow 凭它重载，帧与开场状态在回收时已快照保留。
    private var offscreenRenderReclaimed = false

    private struct CachedEmote {
        let animation: LottieAnimation
        let loopStart: CGFloat
        let loopEnd: CGFloat
        let endFrame: CGFloat
        let recommendedStaticFrame: CGFloat?
        /// 审计 29 项：解析后估算成本（字节），不再是 JSON 文件字节数。
        /// 计价见 loadEmoteFromBundle：JSON 字节 × 解析后模型膨胀系数；
        /// 系数为保守代理而非实测值，实际峰值仍需 Instruments 测量。
        let estimatedCostBytes: Int
        /// 减动效静态帧：必须落在 [0, op) 半开区间内，不得等于 op。
        /// 审计 12 项核实：80 只 loop_end 均 == op，属边界落点；lottie-ios 对
        /// currentFrame == op 渲染末帧还是空白，JSON 无法证明，故静态帧取
        /// min(loopEnd, endFrame - 1)：loopEnd 在区间内时原值不动，仅把 == op 的
        /// 边界情形退一帧。JSON 只能证明落点，渲染结果仍待真机复验。
        var staticFrame: CGFloat {
            guard endFrame > 1 else { return 0 }
            if let recommendedStaticFrame, recommendedStaticFrame >= 0, recommendedStaticFrame < endFrame {
                return recommendedStaticFrame
            }
            return min(loopEnd, endFrame - 1)
        }
    }

    /// 仅解码 Bodymovin 顶层 markers 数组（cm=标记名、tm=帧号）。
    /// 其余字段不建模，JSONDecoder 会跳过未知键。
    private struct EmoteMarkersFile: Decodable {
        struct Marker: Decodable {
            let cm: String
            let tm: CGFloat
        }
        let markers: [Marker]?
    }

    private static var cache: [String: CachedEmote] = [:]
    private static var cacheOrder: [String] = []
    private static let cacheLock = NSLock()
    private static let cacheLimit = 16

    /// 静态帧位图缓存（第 18 轮审计 34 项）：renderedStaticImage 命中模型
    /// 缓存只省解析，每次调用仍新建 LottieAnimationView＋渲染位图＋扫
    /// alpha；心情静态图在时间线／详情反复出现时同一 key＋尺寸会被反复
    /// 渲染。key＝模型 key＋深浅＋尺寸（pt 取整，同屏 scale 相同即同像素）。
    /// 读写均持 cacheLock（后台线程可查命中，真渲染仍只在主线程），与模型
    /// 缓存共用 cacheLock；内存警告时随模型缓存一起清；渲染失败不缓存，
    /// 离窗渲染失败下次调用可重试。
    private static var staticImageCache: [String: UIImage] = [:]
    private static var staticImageCacheOrder: [String] = []
    private static let staticImageCacheLimit = 32
    /// 审计 29 项：数量 + 估算成本双预算，预算单位不再是 JSON 文件字节。
    /// 总成本 = 缓存模型成本 + 存活渲染实例成本（cacheCostBytes + liveRenderCostBytes，
    /// 两项均只在持 cacheLock 时读写）。
    /// 模型成本 = JSON 字节 × parsedModelCostMultiplier：JSON 文本解析成 Lottie
    /// 对象图（层、关键帧、标记等对象）后占用远大于文本本身，旧口径直接以
    /// 文件字节计预算，48MB 预算实际可对应数倍于此的解析后内存，并不保守。
    /// 渲染成本 = 每个已挂接 LottieAnimationView × liveRenderCostPerPlayer：
    /// 每个视图自带一套 CALayer 渲染树与动画状态，缓存逐出清不掉它，旧口径
    /// 完全不计这一项，多表情同屏时峰值被系统性低估。
    /// 48MB 数值不变，但单位变了：可容纳的 JSON 量约降为旧口径的 1/4，
    /// 这是故意的收紧，不是数值笔误。系数与单视图渲染 allowance 均为保守
    /// 代理而非实测值；实际峰值仍需 Instruments 测量、录屏不能证明释放。
    private static let cacheCostBudget = 48 * 1024 * 1024
    /// JSON 字节到解析后对象图的保守膨胀系数（见上；代理值，非实测）。
    private static let parsedModelCostMultiplier = 4
    /// 每个已挂接渲染视图的渲染树 allowance（CALayer 树 + 动画状态；代理值，非实测）。
    private static let liveRenderCostPerPlayer = 512 * 1024
    private static var cacheCostBytes: Int = 0
    private static var liveRenderCostBytes: Int = 0
    /// 存活视图按缓存 key 计的持有数：>0 的条目是共享实例，逐出缓存省不出
    /// 内存（视图仍自持），故 store 逐出时跳过这类条目（见 store 注释）。
    private static var liveHolderCountByKey: [String: Int] = [:]

    /// ①后台解析队列（userInitiated）：只做 Lottie 解析 + markers 解码，不建 UIView。
    /// 与预热队列分开，避免预热排队挡住当前视图急需的解析。
    private static let parseQueue = DispatchQueue(label: "com.beary.emote-parse", qos: .userInitiated)
    /// ②预热队列（utility，串行）：预热解析走这里，优先级低于按需解析，不抢主线程。
    private static let prewarmQueue = DispatchQueue(label: "com.beary.emote-prewarm", qos: .utility)

    /// ②预热集合（只预热当前 trait 的一个版本，不同时预热深浅两版，避免占满 16 条 LRU）：
    /// agree——编辑器心情顺序第 1 位、最常用确认回应，且仅 28KB，几乎零成本；
    /// happy / love——通用高频正向回应，且各约 1.4MB，是小文件里最值得提前解析的两只；
    /// hug / applause / wave——高频社交回应（安慰/喝彩/打招呼），各仅约 30–60KB，成本可忽略。
    /// 刻意不预热 shy（约 7.2MB）与 speechless（约 19.6MB）：两者合计占预热队列绝大部分时间，
    /// 且预热会把它们顶进 LRU 挤掉常用项；它们改为按需后台解析 + PNG 占位更划算。
    /// 下一候选是 cheer（约 1.0MB），如需扩容先加它，不要先加两只巨文件。
    private static let prewarmEmoteKeys = ["agree", "happy", "love", "hug", "applause", "wave"]
    /// 每种外观（light/dark）只预热一次；复用 cacheLock 保护。
    private static var prewarmScheduled: Set<String> = []

    /// 第十一轮 07：在途解析任务表（缓存 key → 等待同一次解析结果的回调）。
    /// parseQueue 与 prewarmQueue 两条队列可能同时解析同一文件（key + 深浅模式
    /// 即 cacheKey，见 cacheKey(for:dark:)）；先到者解析、后到者登记等待、共用
    /// 同一次解析结果，不重复读盘解析。只在持 cacheLock 时读写；发起者解析时
    /// 不持锁，完成后在锁内取走等待者再逐一回调，表内不留过期条目。
    private static var inFlightParses: [String: [(CachedEmote?) -> Void]] = [:]

    /// G24：失败 key 的负缓存（key → 过期时间，TTL 300 秒）：文件缺失/
    /// 解析失败不再每次重复读盘；过期后自动失效、可重试。
    private static var negativeCache: [String: Date] = [:]
    private static let negativeCacheTTL: TimeInterval = 300

    /// M23：存活播放器弱引用登记（减动效开启时对全部存活播放器 stop 回循环段末帧）。
    private static var livePlayers = NSHashTable<BearyEmoteView>.weakObjects()
    private static var reduceMotionObserverInstalled = false
    /// M23：减动效通知观察者 token（App 生命周期内常驻，不移除）。
    private static var reduceMotionObserver: NSObjectProtocol?
    /// 2026-10-29 第 24 项：前台恢复观察者 token（App 生命周期内常驻，不移除，
    /// 与减动效观察者同模式）；后台切回前台时对全部存活播放器调 resumeAfterForeground。
    private static var foregroundResumeObserverInstalled = false
    private static var foregroundResumeObserver: NSObjectProtocol?
    /// 内存警告时先回收离屏渲染、再清未被存活视图持有的缓存（审计 29 项）：
    /// 不停正在播的视图，存活视图自持的模型也不从缓存清（清了也省不出内存）。
    private static var memoryWarningObserver: NSObjectProtocol?
    private static var memoryWarningObserverInstalled = false
    /// 省电状态观察者 token（低电量模式 + thermalState 各一，常驻不移除，
    /// 与减动效观察者同模式）；只装一次，且只在首个天气覆盖层创建时装。
    private static var powerStateObservers: [NSObjectProtocol] = []
    private static var powerStateObserverInstalled = false

    public convenience init(key: String, animated: Bool) {
        self.init(key: key, animated: animated, fallbackImage: nil)
    }

    /// E4 懒加载：deferred=true 时构造不解析 Lottie、不触发预热，只挂静态回退图
    /// （心情为表情 PNG、天气为调用方传的 wx 静态图）；首次用到时调用方调
    /// ensureLoaded() 才真正加载，播放意图（play 前已记的 isPlaying / heldStaticFrame）
    /// 在挂接时兑现。默认 false，旧调用点行为不变。
    private var isDeferredLoad = false
    private var loadStarted = false

    // fallbackImage 补默认值 nil：旧 2 参调用走便捷构造器不变；编辑器心情条
    // 可直接以 (key:animated:deferred:) 调用，省去显式传 nil。
    public init(key: String, animated: Bool, fallbackImage: UIImage? = nil, deferred: Bool = false, pausesForPowerState: Bool = false) {
        self.emoteKey = key
        self.pausesForPowerState = pausesForPowerState
        // 省电状态下创建的天气覆盖层先停静态帧、记下待续播意图，恢复通知再续；
        // 减动效开启时连待续播意图都不记（减动效优先，关减动效不自动重播旧口径不变）。
        self.powerPaused = pausesForPowerState && animated
            && UIAccessibility.isReduceMotionEnabled == false
            && BearyPowerState.isConstrained
        self.isPlaying = animated && UIAccessibility.isReduceMotionEnabled == false && !self.powerPaused
        super.init(frame: .zero)
        self.fallbackImageOverride = fallbackImage
        backgroundColor = .clear
        clipsToBounds = false
        Self.registerLivePlayer(self)
        Self.installReduceMotionObserver()
        Self.installForegroundResumeObserver()
        Self.installMemoryWarningObserver()
        if pausesForPowerState {
            Self.installPowerStateObservers()
        }
        if deferred {
            self.isDeferredLoad = true
            // 只挂静态回退，不解析、不预热；layoutSubviews 会把回退图铺满 bounds。
            self.showFallback(dark: self.isDark)
        } else {
            loadEmote()
            Self.schedulePrewarm(dark: self.isDark)
        }
    }

    /// E4：触发延迟加载（幂等；已加载/已触发时为空操作）。调用方在选择条
    /// 点开时调一次即可，后续 play/showStaticFrame 按原口径走已加载的动画。
    public func ensureLoaded() {
        guard isDeferredLoad, !loadStarted else { return }
        loadStarted = true
        loadEmote()
    }

    deinit {
        // 审计 29 项：未经理 teardown 就释放的视图（如 chip 复用时直接
        // removeFromSuperview 的旧播放器）也要把持有数与渲染成本还回去，
        // 否则该 key 会被永久视为活持有、永不逐出。release 本身幂等。
        releaseAttachedAccounting()
        Self.unregisterLivePlayer(self)
    }

    /// 审计 29 项：释放本视图的预算记账（持有数减一、渲染成本扣回），
    /// 只动静态计数与本视图字段，不动视图层级；teardown 与 deinit 共用。
    private func releaseAttachedAccounting() {
        Self.cacheLock.lock()
        if let key = attachedCacheKey {
            if let count = Self.liveHolderCountByKey[key], count > 1 {
                Self.liveHolderCountByKey[key] = count - 1
            } else {
                Self.liveHolderCountByKey.removeValue(forKey: key)
            }
            attachedCacheKey = nil
        }
        Self.liveRenderCostBytes -= attachedRenderCost
        if Self.liveRenderCostBytes < 0 {
            Self.liveRenderCostBytes = 0
        }
        attachedRenderCost = 0
        Self.cacheLock.unlock()
    }

    private static func registerLivePlayer(_ player: BearyEmoteView) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        livePlayers.add(player)
    }

    private static func unregisterLivePlayer(_ player: BearyEmoteView) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        livePlayers.remove(player)
    }

    /// M23：监听减动效变化通知（只装一次）；开启时对所有存活播放器
    /// stop() 回循环段末帧（减动效下 stop 显示完成帧，见 stop）。关闭时不自动重播（等调用方下次 play）。
    private static func installReduceMotionObserver() {
        cacheLock.lock()
        let installed = reduceMotionObserverInstalled
        if !installed {
            reduceMotionObserverInstalled = true
        }
        cacheLock.unlock()
        guard !installed else { return }
        reduceMotionObserver = NotificationCenter.default.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main) { _ in
            guard UIAccessibility.isReduceMotionEnabled else { return }
            cacheLock.lock()
            let players = livePlayers.allObjects
            cacheLock.unlock()
            for player in players {
                player.stop()
            }
        }
    }

    /// 本视图当前是否被省电状态按住（非天气覆盖层恒 false）；
    /// 吃紧判定走 BearyPowerState 唯一入口（fair 及以下照常播）。
    private var isPowerConstrained: Bool {
        pausesForPowerState && BearyPowerState.isConstrained
    }

    /// 监听低电量模式与 thermalState 变化（只装一次）；变化时对全部存活的
    /// 天气覆盖层统一停静态帧 / 续播。不提示用户，界面只表现为动图停/续。
    private static func installPowerStateObservers() {
        cacheLock.lock()
        let installed = powerStateObserverInstalled
        if !installed {
            powerStateObserverInstalled = true
        }
        cacheLock.unlock()
        guard !installed else { return }
        let names = BearyPowerState.changeNotificationNames
        powerStateObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                cacheLock.lock()
                let players = livePlayers.allObjects
                cacheLock.unlock()
                for player in players where player.pausesForPowerState {
                    player.powerStateDidChange()
                }
            }
        }
    }

    /// 省电状态变化：吃紧时停在静态帧（完成帧，与减动效同帧）并记待续播；
    /// 恢复时只续此前被按住的，减动效开启时不续（减动效优先，且待续播意图
    /// 随减动效观察者的 stop() 一并清掉，不会在关减动效后擅自重播）。
    private func powerStateDidChange() {
        if BearyPowerState.isConstrained {
            guard isPlaying || powerPaused else { return }
            powerPaused = UIAccessibility.isReduceMotionEnabled == false
            isPlaying = false
            freezeStaticFrame()
            return
        }
        resumePowerPausedIfNeeded()
    }

    /// 省电恢复续播（恢复通知 / 前台恢复 / 回窗共用，幂等）：只续此前被按住的；
    /// 减动效开启时清意图不续（减动效优先）；离窗时保留意图不空转，等回窗再续
    /// （didMoveToWindow 调用本方法），与离窗 stop 清意图的口径不冲突——离窗
    /// stop 已清掉的意图不会被这里捡回来。
    private func resumePowerPausedIfNeeded() {
        guard powerPaused, BearyPowerState.isConstrained == false else { return }
        guard UIAccessibility.isReduceMotionEnabled == false else {
            powerPaused = false
            return
        }
        guard window != nil else { return }
        powerPaused = false
        guard fallbackImageView == nil, animationView != nil, currentEmote != nil else {
            // 仍在后台解析或 PNG 占位：只记起播意图，挂接时兑现，不丢。
            isPlaying = true
            return
        }
        isPlaying = true
        resumePlayback()
    }

    /// 停在静态帧（完成帧）并作废在途播放回调；不动 isPlaying / powerPaused，
    /// 意图由调用方先记好。尚无动画视图（解析中/回退图）时无帧可停，挂接时
    /// attachCachedEmote 按 powerPaused 落静态帧。
    private func freezeStaticFrame() {
        playbackGeneration += 1
        if let view = animationView, let cached = currentEmote {
            view.stop()
            view.currentFrame = cached.staticFrame
        }
    }

    /// 2026-10-29 第 24 项：前台恢复观察者（只装一次，常驻不移除；与减动效
    /// 观察者同模式）。根因：Lottie 的 playOnce→循环接力在 App 后台挂起时
    /// 可能被打断——completion 以 finished=false 回调即不再进循环，isPlaying
    /// 仍为真但动画已死，切回前台后全部表情停住。恢复时只对 isPlaying 为真
    /// 且仍在窗口内的播放器续播（resumeAfterForeground 内再守门），各面
    /// （Feed/时间线/详情/个人页/编辑器心情条等）共用此一处逻辑，不各处另造。
    private static func installForegroundResumeObserver() {
        cacheLock.lock()
        let installed = foregroundResumeObserverInstalled
        if !installed {
            foregroundResumeObserverInstalled = true
        }
        cacheLock.unlock()
        guard !installed else { return }
        foregroundResumeObserver = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            cacheLock.lock()
            let players = livePlayers.allObjects
            cacheLock.unlock()
            for player in players {
                player.resumeAfterForeground()
            }
        }
    }

    /// 前台恢复：后台挂起可能打断 playOnce→循环的接力（见上），isPlaying 仍为真
    /// 但动画已死。本方法走与 play() 恢复同一条 resumePlayback()：已在循环段
    /// 的从当前帧续循环，开场未完的从当前帧播到 op 再进循环，一律不回 0 帧
    /// 重画描线；减动效下不恢复播放（仍停完成帧，口径不变）；冻结静态帧
    /// （heldStaticFrame，如心情条未选中项旧口径）的与已离窗的不动。
    func resumeAfterForeground() {
        // 后台期间省电状态可能已变（在设置里开低电量模式等），通知与前台恢复
        // 谁先到不保证：先按现值对齐，被按住的停静态帧等恢复通知，不抢播。
        if isPowerConstrained {
            if isPlaying {
                powerPaused = UIAccessibility.isReduceMotionEnabled == false
                isPlaying = false
                freezeStaticFrame()
            }
            return
        }
        // 对称对齐：后台期间省电已恢复但恢复通知未兑现时，这里补续，不卡静态帧。
        resumePowerPausedIfNeeded()
        guard isPlaying, window != nil else { return }
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        // 省电恢复通知刚续播过时不重复 resumePlayback（代次作废+重起播会闪）；
        // 后台死播时 isAnimationPlaying 为 false，照常走下面的恢复。
        if let view = animationView, view.isAnimationPlaying { return }
        guard animationView != nil, currentEmote != nil else {
            // 仍在后台解析或 PNG 占位：只保住起播意图，挂接时兑现，不丢。
            if fallbackImageView != nil { isPlaying = true }
            return
        }
        resumePlayback()
    }

    /// 内存警告观察者（只装一次，常驻不移除）：收到警告时按“离屏渲染优先”
    /// 的顺序清理——先回收离屏渲染实例（可见播放器不动），再清未被存活
    /// 视图持有的缓存。审计 29 项修正旧口径：旧口径连存活视图自持的模型
    /// 也从缓存字典里清掉，但共享实例仍在视图手里，实际一字节没省，
    /// 只是逼下次加载重解析；活持有条目因此保留，只清真正能省出内存的
    /// 未持有条目。官方 PNG 静态回退图不受影响（解析失败 / 未加载时仍走它）。
    private static func installMemoryWarningObserver() {
        cacheLock.lock()
        let installed = memoryWarningObserverInstalled
        if !installed {
            memoryWarningObserverInstalled = true
        }
        cacheLock.unlock()
        guard !installed else { return }
        memoryWarningObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Self.reclaimOffscreenRenderInstances()
            Self.clearUnheldCacheEntries()
        }
    }

    /// 审计 29 项：只清未被存活视图持有的缓存条目（调用方须不持 cacheLock；
    /// 本方法自己加锁）。活持有条目跳过，理由见内存警告观察者注释。
    private static func clearUnheldCacheEntries() {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let order = cacheOrder
        for key in order where (liveHolderCountByKey[key] ?? 0) == 0 {
            if let removed = cache.removeValue(forKey: key) {
                cacheCostBytes -= removed.estimatedCostBytes
            }
        }
        cacheOrder.removeAll(where: { cache[$0] == nil })
        if cacheCostBytes < 0 {
            cacheCostBytes = 0
        }
        // 第 18 轮审计 34 项：静态帧位图缓存随内存警告一起清——位图已交出
        // 的调用方自持引用，清字典只释放无人持有的那份，不影响在屏附件。
        staticImageCache.removeAll()
        staticImageCacheOrder.removeAll()
    }

    /// 审计 29 项：回收全部离屏渲染实例（window == nil 的存活播放器），
    /// 可见播放器一律不动。须在主线程执行视图摘除；非主线程调用时转主
    /// 线程异步执行，不在后台线程碰视图层级。内存警告时由观察者调用，
    /// 其它调用方（如 cell 离屏清理）也可显式调用，不改变播放口径本身。
    public static func reclaimOffscreenRenderInstances() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { Self.reclaimOffscreenRenderInstances() }
            return
        }
        cacheLock.lock()
        let players = livePlayers.allObjects
        cacheLock.unlock()
        for player in players {
            player.reclaimOffscreenRender()
        }
    }

    /// 审计 29 项：单个离屏渲染回收。只对已离窗（window == nil）且已有
    /// 渲染视图的播放器生效；可见播放器与仅挂 PNG 回退图的播放器不动。
    /// 回收等价于离屏停播 + 摘渲染树：isPlaying 置 false（与 didMoveToWindow
    /// 离窗时 stop() 的口径一致，回窗不自动起播，仍由调用方 play() 恢复），
    /// 但 introPlayed / 暂停帧 / 静态帧快照保留，回窗重载后调用方 play()
    /// 走恢复路径、不回 0 帧重播开场；减动效静态帧口径亦不变。
    public func reclaimOffscreenRender() {
        guard window == nil, animationView != nil else { return }
        let wasIntroPlayed = introPlayed
        let wasHeldStaticFrame = heldStaticFrame
        let preservedFrame = heldStaticFrame ? nil : (pausedFrame ?? animationView?.currentFrame)
        teardownContent()
        isPlaying = false
        powerPaused = false
        introPlayed = wasIntroPlayed
        heldStaticFrame = wasHeldStaticFrame
        pausedFrame = preservedFrame
        offscreenRenderReclaimed = true
    }

    /// 离屏停播：cell 滚出可视区会被 tableView 移出层级（window 变 nil），此时停播，
    /// 避免不可见 cell 的动画继续消耗；切 tab 只改 isHidden 不离窗，故切页停播不在此
    /// 覆盖（需控制器层钩子，见批报告）。
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stop()
            return
        }
        // 审计 29 项：被离屏回收过的播放器回窗时重载。重载走不 teardown 的
        // startLoadEmote（回收时快照已保留，二次 teardown 会清掉快照）；
        // animationView 已存在时不重载（避免叠加第二个渲染视图），
        // 标记照常清除；回窗本身不自动起播，仍由调用方 play() 恢复。
        if offscreenRenderReclaimed {
            offscreenRenderReclaimed = false
            if animationView == nil {
                startLoadEmote()
            }
        }
        // 主题跟随补刷：离窗期间错过深浅切换（或创建时不在窗内、trait 通知
        // 的 previous 为 nil 被旧口径丢弃）的播放器，回窗时按当前 trait 把
        // 已挂版本换成对应深浅版；已是当前版本时为空操作，不重载、不重播、
        // 不改播放状态。回收重载已按当前 trait 取版时，此处同样为空操作。
        refreshForCurrentTrait()
        // 离窗期间省电恢复只保留了待续播意图（不空转），回窗在此兑现。
        resumePowerPausedIfNeeded()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        animationView?.frame = bounds
        fallbackImageView?.frame = bounds
    }

    /// 主题跟随：按当前 trait 把已挂内容换成对应深浅版本（只换版本，保留帧
    /// 位置、循环阶段和播放状态，不重播开场描线）。已是当前版本时为空操作；
    /// 尚未挂接任何内容时也为空操作（待挂的加载会直接用当前 trait 取版）。
    /// 调用方：traitCollectionDidChange（通知到达时）与 didMoveToWindow
    /// （离窗期间错过通知、回窗时补刷）。
    private func refreshForCurrentTrait() {
        guard let attached = attachedDark, attached != isDark else { return }
        // E4：延迟加载尚未触发时，深浅切换只换静态回退图，不因此提前解析。
        if isDeferredLoad && !loadStarted {
            fallbackImageView?.removeFromSuperview()
            fallbackImageView = nil
            showFallback(dark: self.isDark)
            return
        }
        // 主题切换（同一表情）：只换深浅版本，保留帧位置、循环阶段和播放状态，
        // 不重播开场描线。快照必须在 teardown 之前取：teardown 会清 introPlayed /
        // pausedFrame，且 loadEmote 内部还会再 teardown 一次，故恢复后的快照不能
        // 经 loadEmote 走——这里 teardown 一次后恢复快照，再走不 teardown 的
        // startLoadEmote()；代次仍递增一次，旧后台解析与旧播放回调照常作废。
        // 帧取 pausedFrame 优先（stop 捕获的暂停帧比 stop 后的 currentFrame 准），
        // 否则取当前帧；冻结静态帧（heldStaticFrame）时不取帧，挂接仍走静态帧。
        // 尚无动画视图且无暂停帧（仍在 PNG 占位 / 后台解析）时快照为空，挂接时
        // 按新内容首播 / 静态口径走，行为与旧路径一致。
        let wasPlaying = isPlaying
        let wasPowerPaused = powerPaused
        let wasIntroPlayed = introPlayed
        let wasHeldStaticFrame = heldStaticFrame
        let preservedFrame = heldStaticFrame ? nil : (pausedFrame ?? animationView?.currentFrame)
        teardownContent()
        isPlaying = wasPlaying
        powerPaused = wasPowerPaused
        introPlayed = wasIntroPlayed
        heldStaticFrame = wasHeldStaticFrame
        pausedFrame = preservedFrame
        startLoadEmote()
        Self.schedulePrewarm(dark: self.isDark)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 外观未变（如仅字号档变化）不碰内容；previous 为 nil 是首次指派，
        // 不能直接断定无变化，交给 refreshForCurrentTrait 按已挂版本比对
        // （已是当前版本即为空操作）。
        if let previous = previousTraitCollection,
           !traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            return
        }
        refreshForCurrentTrait()
    }

    /// 开始播放（首次 / 恢复共用，幂等）：
    /// - 首次：先播 0 到 op 一次，完成后进入 loop_start 到 loop_end 的无限循环；
    /// - 恢复（stop/切 tab/滚出后再回来）：已播过开场的从暂停帧/当前帧继续，
    ///   循环段内续循环、开场中续到 op 再进循环，绝不回 0 帧重画描线；
    /// - 已在播：直接返回，不重播（旧 play() 每次都进 startPlayback 从 0 播，
    ///   是“已有元素重新长一遍”的根因；isPlaying 只是意图，Lottie 死播时
    ///   isAnimationPlaying 为 false，仍会落到恢复分支，不被本行误挡）。
    /// 主动想从头播一次时调 replayFromStart()，不要 stop() + play()。
    /// 减动效开启时只显示循环段末帧（完成帧），口径不变。
    /// 后台加载中调用 play 时视图上还是 PNG 占位：只记下起播意图就返回，
    /// 挂接时 attachCachedEmote 见 isPlaying 为真即起播，不丢这次 play；
    /// 永久回退（解析失败）时该意图无动画可播，无害。
    public func play() {
        heldStaticFrame = false
        if isPowerConstrained {
            // 省电吃紧时 play 只记待续播意图、停静态帧；减动效下连意图都不记。
            powerPaused = UIAccessibility.isReduceMotionEnabled == false
            isPlaying = false
            freezeStaticFrame()
            return
        }
        powerPaused = false
        guard fallbackImageView == nil else {
            isPlaying = UIAccessibility.isReduceMotionEnabled == false
            return
        }
        if UIAccessibility.isReduceMotionEnabled {
            isPlaying = false
            pausedFrame = nil
            if let view = animationView, let cached = currentEmote {
                view.currentFrame = cached.staticFrame
            }
            return
        }
        if isPlaying, let view = animationView, view.isAnimationPlaying {
            return
        }
        isPlaying = true
        if introPlayed {
            resumePlayback()
        } else {
            startPlayback()
        }
    }

    /// 主动重播：唯一从 0 帧重播的入口。引导页点中表情“从头播一次”用，
    /// 其余恢复场景一律走 play()，不要用 stop() + play() 拼重播——stop()
    /// 现在保帧，拼出来的会是恢复而非重播。减动效下仍只置静态帧，不播。
    public func replayFromStart() {
        heldStaticFrame = false
        if isPowerConstrained {
            powerPaused = UIAccessibility.isReduceMotionEnabled == false
            isPlaying = false
            introPlayed = false
            pausedFrame = nil
            freezeStaticFrame()
            return
        }
        powerPaused = false
        guard fallbackImageView == nil else {
            isPlaying = UIAccessibility.isReduceMotionEnabled == false
            return
        }
        if UIAccessibility.isReduceMotionEnabled {
            isPlaying = false
            if let view = animationView, let cached = currentEmote {
                view.currentFrame = cached.staticFrame
            }
            return
        }
        isPlaying = true
        introPlayed = false
        pausedFrame = nil
        startPlayback()
    }

    /// 停止播放：停在当前帧，不回 0 帧。资产口径：首播是 0→op 的描线过程，
    /// 0 帧是描线未完成态（线未画完），停回 0 帧会把已画完的熊退回未完成态；
    /// 当前帧才是用户最后看到的完成/进行态。减动效开启时停在循环段末帧
    /// （完成帧），这也是减动效通知观察者调用本方法时应有的静态态。
    /// 实现与注释一致：先记帧再调 Lottie stop()，停后再把记下的帧写回去——
    /// Lottie stop() 本身不保证保帧（showStaticFrame 在 stop 后特意补帧
    /// 即是证据），不补写就会丢帧。回退静态图时为空操作。
    public func stop() {
        isPlaying = false
        powerPaused = false
        heldStaticFrame = false
        if let view = animationView {
            pausedFrame = view.currentFrame
        }
        playbackGeneration += 1
        if let view = animationView {
            view.stop()
            if UIAccessibility.isReduceMotionEnabled, let cached = currentEmote {
                view.currentFrame = cached.staticFrame
                pausedFrame = nil
            } else if let paused = pausedFrame {
                view.currentFrame = paused
            }
        }
    }

    /// 冻结静态帧：不播放，只停在循环段末帧（完成帧）。未加载完成时先记
    /// heldStaticFrame，后台挂接时 attachCachedEmote 按此置静态帧，不回 0 帧；
    /// 已是 PNG 回退时本身就是静态图，无操作。供心情面板“只播选中、其余
    /// 冻结”用，与 stop()（停在当前帧）不同。
    public func showStaticFrame() {
        isPlaying = false
        powerPaused = false
        heldStaticFrame = true
        // 冻结不是暂停：恢复时以静态帧（currentFrame）为准，不以旧暂停帧为准。
        pausedFrame = nil
        playbackGeneration += 1
        if let view = animationView, let cached = currentEmote {
            view.stop()
            view.currentFrame = cached.staticFrame
        }
    }

    private var isDark: Bool {
        traitCollection.userInterfaceStyle == .dark
    }

    private func loadEmote() {
        teardownContent()
        startLoadEmote()
    }

    /// 不 teardown 的加载本体：换内容走 loadEmote()；主题切换在 teardown 后
    /// 恢复快照，再走这里，避免第二次 teardown 把快照清掉。
    private func startLoadEmote() {
        // 审计 29 项：任何一次主动重载都消费掉离屏回收标记（回窗重载与
        // 主题切换重载共用此入口，标记不跨次残留；didMoveToWindow 另有
        // animationView 非空时的守门，见该方法注释）。
        offscreenRenderReclaimed = false
        let dark = isDark
        let cacheKey = Self.cacheKey(for: emoteKey, dark: dark)
        // 缓存命中：只建 LottieAnimationView，不做任何解析，仍可同步挂接。
        if let cached = Self.cachedHit(for: cacheKey) {
            self.attachCachedEmote(cached)
            return
        }
        // 未命中：先挂 PNG 占位（布局不空、不卡主线程），再决定是否后台解析。
        self.showFallback(dark: dark)
        // G24 负缓存期内（文件缺失/解析失败 300 秒内）：不重复读盘、不派发后台解析。
        if Self.isNegativeCached(cacheKey) {
            return
        }
        // ①首次解析走后台：teardown 之后取到的代次，completion 回主线程时凭它验旧。
        let generation = self.loadGeneration
        let key = self.emoteKey
        Self.loadEmoteInBackground(for: key, dark: dark) { [weak self] loaded in
            guard let self = self else { return }
            guard self.loadGeneration == generation else { return }
            guard self.isDark == dark else { return }
            guard self.animationView == nil else { return }
            guard let loaded = loaded else { return }
            self.attachCachedEmote(loaded)
        }
    }

    /// 主线程专用：把已解析好的缓存项挂成 Lottie 视图（建视图、定初始帧/起播）。
    /// 调用方保证在主线程：loadEmote 的缓存命中分支、后台解析的 completion（已回主线程）。
    /// 不调 teardownContent——它会递增 loadGeneration，挂接完成不应再动代次；
    /// 这里只摘掉 PNG 占位。
    private func attachCachedEmote(_ cached: CachedEmote) {
        fallbackImageView?.removeFromSuperview()
        fallbackImageView = nil
        animationView?.removeFromSuperview()
        animationView = nil
        currentEmote = cached
        attachedDark = self.isDark
        let view = LottieAnimationView(animation: cached.animation)
        // 审计 29 项：挂接即记账——模型成本已在缓存成本里（共享实例只计
        // 一次），这里只加持有数与本视图的渲染树 allowance；teardown /
        // deinit 时由 releaseAttachedAccounting 原数还回。
        let attachKey = Self.cacheKey(for: emoteKey, dark: self.isDark)
        Self.cacheLock.lock()
        Self.liveHolderCountByKey[attachKey, default: 0] += 1
        attachedCacheKey = attachKey
        attachedRenderCost = Self.liveRenderCostPerPlayer
        Self.liveRenderCostBytes += attachedRenderCost
        Self.cacheLock.unlock()
        view.contentMode = .scaleAspectFit
        view.backgroundColor = .clear
        view.clipsToBounds = false
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
        animationView = view
        if powerPaused || (isPowerConstrained && isPlaying) {
            // 省电停帧：挂接即落静态帧，不起播；待续播意图保留，恢复通知续播。
            // 减动效同时开启时清掉意图（减动效优先，同帧显示、无视觉差）。
            if UIAccessibility.isReduceMotionEnabled {
                powerPaused = false
            } else if isPlaying {
                powerPaused = true
            }
            isPlaying = false
            view.currentFrame = cached.staticFrame
        } else if UIAccessibility.isReduceMotionEnabled {
            // ③减动效完成帧：cached.staticFrame（即 loop_end 标记，但恒退到 [0, op) 内，
            // 见 staticFrame 注释；标记缺失时 loadEmoteFromBundle 已兜底为 op，
            // 零长段已兜底为整段末帧，再由 staticFrame 退一帧）。
            view.currentFrame = cached.staticFrame
        } else if isPlaying {
            // 新内容挂接时 introPlayed 恒为 false（teardown 已清零），走首播；
            // 主题切换挂接时 introPlayed / 暂停帧已恢复：有暂停帧即走恢复，
            // 不论开场是否已播完——恢复路径会把开场中帧续到 op 再进循环，
            // 循环段内帧先播剩余片段再接回完整循环（见 resumePlayback），不回 0。
            if introPlayed || pausedFrame != nil {
                resumePlayback()
            } else {
                startPlayback()
            }
        } else if heldStaticFrame {
            view.currentFrame = cached.staticFrame
        } else if let paused = pausedFrame, paused >= 0, paused < cached.endFrame {
            // 主题切换保留的停播帧：停在原帧的新深浅版本，不跳完成帧；
            // pausedFrame 保留，之后 play() 按既有口径走（已播开场者从该帧恢复）。
            // == op 的边界不取，落到下面静态帧分支（与 staticFrame 的 [0, op) 口径一致）。
            view.currentFrame = paused
        } else {
            // 扫荡 B：不播放的静态表情同样停完成帧，不回 0 帧。
            // 0 帧是描线未完成态（见 stop() 注释）：animated:false 的心情位
            // （详情/卡片/草稿心情 chip、引导页初始态）从不调 play()，旧口径
            // 在 Lottie 挂接后把已完整的 PNG 占位换成未画完的 0 帧，全程残缺；
            // 完成帧与 PNG 占位一致，挂接无闪变。减动效分支本就走完成帧，
            // 本分支与之对齐；heldStaticFrame 分支保留，语义不变。
            view.currentFrame = cached.staticFrame
        }
    }

    /// PNG 占位：未命中缓存时的即时静态内容，也是解析失败后的最终回退。
    private func showFallback(dark: Bool) {
        // 互斥：挂静态回退前摘掉旧回退/动态层，防两层叠显。
        fallbackImageView?.removeFromSuperview()
        fallbackImageView = nil
        animationView?.removeFromSuperview()
        animationView = nil
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .clear
        imageView.clipsToBounds = false
        imageView.frame = bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if BearyText.festivalRecommendedStaticFrames[emoteKey] != nil {
            // This pack intentionally ships Lottie only, in both themes.
            // Do not report a missing PNG while its bundled JSON is loading.
            imageView.image = fallbackImageOverride
        } else {
            imageView.image = fallbackImageOverride ?? BearyEmoteImages.image(for: emoteKey, dark: dark)
        }
        addSubview(imageView)
        fallbackImageView = imageView
        attachedDark = dark
    }

    /// 第十一轮 07：同 key 解析合并入口——按缓存 key（表情 key + 深浅模式）
    /// 合并在途解析。先到者成为发起者（在当前队列上复用 cachedEmoteEntry
    /// 解析并写缓存），后到者登记等待、共用同一次解析结果；发起者完成后
    /// 在锁内取走等待者逐一回调。发起者注册在途后不会再有第二个发起者；
    /// 若此前已有发起者完成并写缓存，cachedEmoteEntry 直接命中，不重复解析。
    /// completion 的调用线程与发起者所在队列一致（按需路径随后回主线程，
    /// 见 loadEmoteInBackground；预热路径直接丢弃）。
    private static func loadEmoteEntryCoalesced(for key: String, dark: Bool, completion: @escaping (CachedEmote?) -> Void) {
        let cacheKey = Self.cacheKey(for: key, dark: dark)
        cacheLock.lock()
        if inFlightParses[cacheKey] != nil {
            inFlightParses[cacheKey]?.append(completion)
            cacheLock.unlock()
            return
        }
        inFlightParses[cacheKey] = []
        cacheLock.unlock()
        let loaded = Self.cachedEmoteEntry(for: key, dark: dark)
        cacheLock.lock()
        let waiters = inFlightParses.removeValue(forKey: cacheKey) ?? []
        cacheLock.unlock()
        completion(loaded)
        waiters.forEach { $0(loaded) }
    }

    /// ①后台解析入口（静态方法，不持有任何视图）：parseQueue 上同步解析并写缓存，
    /// 再回主线程调 completion。视图是否已释放、是否已换批内容，由调用方在 completion
    /// 里用 [weak self] + loadGeneration 验——本方法本身不判断视图存活。
    /// 同 key 的在途解析合并，见 loadEmoteEntryCoalesced。
    private static func loadEmoteInBackground(for key: String, dark: Bool, completion: @escaping (CachedEmote?) -> Void) {
        parseQueue.async {
            Self.loadEmoteEntryCoalesced(for: key, dark: dark) { loaded in
                DispatchQueue.main.async {
                    completion(loaded)
                }
            }
        }
    }


    /// ②预热调度：先占位标记防重复，再在 utility 队列上延迟 1 秒顺序解析。
    /// 延迟是给按需解析让路：首个视图自己的解析走 userInitiated 队列先跑，1 秒内大概率已写缓存，
    /// 预热循环里命中缓存即跳过；与按需解析同时在途时登记等待、共用同一次解析结果，
    /// 不重复解析同一只（见 loadEmoteEntryCoalesced）。
    private static func schedulePrewarm(dark: Bool) {
        let variant = dark ? "dark" : "light"
        cacheLock.lock()
        let already = prewarmScheduled.contains(variant)
        if !already {
            prewarmScheduled.insert(variant)
        }
        cacheLock.unlock()
        guard !already else { return }
        prewarmQueue.asyncAfter(deadline: .now() + 1.0) {
            for key in Self.prewarmEmoteKeys {
                Self.loadEmoteEntryCoalesced(for: key, dark: dark) { _ in }
            }
        }
    }

    private func teardownContent() {
        // 审计 29 项：先还预算记账，再摘视图（记账幂等；主题切换随后
        // 重挂接时会重新记入，净效果为旧深浅版出账、新版入账）。
        releaseAttachedAccounting()
        playbackGeneration += 1
        loadGeneration += 1
        // 换内容：新内容的开场要重新首播，旧暂停帧作废。主题切换同样先经
        // 这里清零，但 traitCollectionDidChange 随后立即恢复快照，只换深浅
        // 版本、不重播（见该方法注释），故本方法的清零不等于主题切换重播。
        introPlayed = false
        pausedFrame = nil
        animationView?.removeFromSuperview()
        animationView = nil
        fallbackImageView?.removeFromSuperview()
        fallbackImageView = nil
        currentEmote = nil
        attachedDark = nil
    }

    private func startPlayback() {
        guard let view = animationView, let cached = currentEmote else { return }
        if UIAccessibility.isReduceMotionEnabled || isPowerConstrained {
            if isPowerConstrained, UIAccessibility.isReduceMotionEnabled == false {
                powerPaused = true
                isPlaying = false
            }
            view.currentFrame = cached.staticFrame
            return
        }
        playbackGeneration += 1
        let generation = playbackGeneration
        view.play(fromFrame: 0, toFrame: cached.endFrame, loopMode: .playOnce) { [weak self] finished in
            guard let self = self else { return }
            guard finished else { return }
            guard self.playbackGeneration == generation else { return }
            guard self.isPlaying else { return }
            guard UIAccessibility.isReduceMotionEnabled == false, self.isPowerConstrained == false else { return }
            // 开场播完才算 introPlayed：此后一切恢复都不再回 0 帧。
            self.introPlayed = true
            self.animationView?.play(fromFrame: cached.loopStart, toFrame: cached.loopEnd, loopMode: .loop) { _ in }
        }
    }

    /// 恢复播放（play() / 前台恢复共用，幂等由调用方 isAnimationPlaying 守门）：
    /// 暂停帧落在循环段内时先单次播剩余片段（暂停帧→loopEnd），播完再接回
    /// loopStart→loopEnd 的完整循环；暂停在开场中、或循环段之后尾段时，
    /// 从当前帧播到 op 再进循环；帧已到 op 时直接进循环，避免 0 长 playOnce
    /// 无回调。三种路径都不回 0 帧，开场描线只在首播出现一次。
    private func resumePlayback() {
        guard let view = animationView, let cached = currentEmote else { return }
        if UIAccessibility.isReduceMotionEnabled || isPowerConstrained {
            if isPowerConstrained, UIAccessibility.isReduceMotionEnabled == false {
                powerPaused = true
                isPlaying = false
            }
            view.currentFrame = cached.staticFrame
            return
        }
        let frame = pausedFrame ?? view.currentFrame
        pausedFrame = nil
        let clamped = min(max(frame, 0), cached.endFrame)
        playbackGeneration += 1
        let generation = playbackGeneration
        if introPlayed, clamped >= cached.loopStart, clamped < cached.loopEnd {
            // 剩余片段只播一次：直接以该子段 .loop 会令 Lottie 重复子段、
            // 永不回 loopStart；播完后以代次检查守门（与下面 playOnce 分支
            // 同口径：中途 stop / 新播放 / 减动效均不再接循环），再接回
            // loopStart→loopEnd 的完整循环。
            view.play(fromFrame: clamped, toFrame: cached.loopEnd, loopMode: .playOnce) { [weak self] finished in
                guard let self = self else { return }
                guard finished else { return }
                guard self.playbackGeneration == generation else { return }
                guard self.isPlaying else { return }
                guard UIAccessibility.isReduceMotionEnabled == false, self.isPowerConstrained == false else { return }
                self.animationView?.play(fromFrame: cached.loopStart, toFrame: cached.loopEnd, loopMode: .loop) { _ in }
            }
            return
        }
        if clamped >= cached.endFrame {
            view.play(fromFrame: cached.loopStart, toFrame: cached.loopEnd, loopMode: .loop) { _ in }
            return
        }
        view.play(fromFrame: clamped, toFrame: cached.endFrame, loopMode: .playOnce) { [weak self] finished in
            guard let self = self else { return }
            guard finished else { return }
            guard self.playbackGeneration == generation else { return }
            guard self.isPlaying else { return }
            guard UIAccessibility.isReduceMotionEnabled == false, self.isPowerConstrained == false else { return }
            self.introPlayed = true
            self.animationView?.play(fromFrame: cached.loopStart, toFrame: cached.loopEnd, loopMode: .loop) { _ in }
        }
    }

    private static func cacheKey(for key: String, dark: Bool) -> String {
        dark ? "\(key)#dark" : "\(key)#light"
    }

    private static func cachedEmoteEntry(for key: String, dark: Bool) -> CachedEmote? {
        let cacheKey = Self.cacheKey(for: key, dark: dark)
        if isNegativeCached(cacheKey) {
            return nil
        }
        if let hit = cachedHit(for: cacheKey) {
            return hit
        }
        guard let loaded = loadEmoteFromBundle(for: key, dark: dark) else {
            storeNegative(cacheKey)
            return nil
        }
        store(loaded, for: cacheKey)
        return loaded
    }

    /// G24：负缓存命中判断（过期条目顺手清除，过期后可重试）。
    private static func isNegativeCached(_ cacheKey: String) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let expiry = negativeCache[cacheKey] else { return false }
        if expiry > Date() {
            return true
        }
        negativeCache.removeValue(forKey: cacheKey)
        return false
    }

    private static func storeNegative(_ cacheKey: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        negativeCache[cacheKey] = Date().addingTimeInterval(negativeCacheTTL)
    }

    private static func cachedHit(for cacheKey: String) -> CachedEmote? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let hit = cache[cacheKey] else { return nil }
        cacheOrder.removeAll(where: { $0 == cacheKey })
        cacheOrder.append(cacheKey)
        return hit
    }

    private static func staticImageCacheKey(for key: String, dark: Bool, size: CGSize) -> String {
        "\(key)|\(dark ? "dark" : "light")|\(Int(size.width))x\(Int(size.height))"
    }

    private static func staticImageCacheHit(for cacheKey: String) -> UIImage? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let hit = staticImageCache[cacheKey] else { return nil }
        staticImageCacheOrder.removeAll(where: { $0 == cacheKey })
        staticImageCacheOrder.append(cacheKey)
        return hit
    }

    private static func storeStaticImage(_ image: UIImage, for cacheKey: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        staticImageCache[cacheKey] = image
        staticImageCacheOrder.removeAll(where: { $0 == cacheKey })
        staticImageCacheOrder.append(cacheKey)
        while staticImageCacheOrder.count > staticImageCacheLimit {
            guard let oldest = staticImageCacheOrder.first else { break }
            staticImageCacheOrder.removeFirst()
            staticImageCache.removeValue(forKey: oldest)
        }
    }

    private static func store(_ value: CachedEmote, for cacheKey: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let old = cache[cacheKey] {
            cacheCostBytes -= old.estimatedCostBytes
        }
        cache[cacheKey] = value
        cacheCostBytes += value.estimatedCostBytes
        cacheOrder.removeAll(where: { $0 == cacheKey })
        cacheOrder.append(cacheKey)
        // 数量 + 估算成本双预算（审计 29 项）：超任一预算即淘汰，淘汰
        // 顺序按估算成本从大到小（大文件先淘汰）；新存入的条目最后才动，
        // 避免刚存入即被逐出导致大文件反复解析；只剩新条目时即使仍超
        // 预算也保留，不做空缓存。
        // 关键修正：逐出只选未被存活视图持有的条目。存活视图持有的模型
        // 是共享实例，逐出缓存后实例仍在视图手里，一字节没省，只会逼
        // 下次加载重解析；故活持有条目跳过。若全部为活持有，超支部分
        // 由存活渲染承担，循环即停，不逐空缓存（预算超支此时是真实的
        // 存活峰值，不是缓存能解决的，见 PR 描述的 Instruments 待测项）。
        while (cacheOrder.count > cacheLimit || cacheCostBytes + liveRenderCostBytes > cacheCostBudget) && cacheOrder.count > 1 {
            let candidates = cacheOrder.filter({ $0 != cacheKey && (liveHolderCountByKey[$0] ?? 0) == 0 })
            guard let key = candidates.max(by: { (cache[$0]?.estimatedCostBytes ?? 0) < (cache[$1]?.estimatedCostBytes ?? 0) }) else { break }
            if let removed = cache.removeValue(forKey: key) {
                cacheCostBytes -= removed.estimatedCostBytes
            }
            cacheOrder.removeAll(where: { $0 == key })
        }
        if cacheCostBytes < 0 {
            cacheCostBytes = 0
        }
    }

    private static func loadEmoteFromBundle(for key: String, dark: Bool) -> CachedEmote? {
        let name = dark ? "\(key)_dark" : key
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
            BearyLog.debug(tag: "BearyEmote", "load failed key=%@ dark=%@ reason=missing-json", key, dark ? "dark" : "light")
            return nil
        }
        // G24：op 取自 Lottie 解析后的模型（endFrame）。循环标记取自
        // JSON 原文件：所钉 Lottie 4.6.1 里模型上的 markers 是
        // internal、marker(named:) 也不存在（CI #44 实证），故直接解码
        // markers 数组（cm=名、tm=帧号，与旧 Marker.time 同值）。
        // R2 G-26：文件只读一次，解析与 markers 共用同一份 Data，
        // 不再 filepath 读一遍、markers 再读一遍；上层自有缓存＋
        // inFlight 合并已覆盖重复解析，资产无外置图片引用。
        guard let data = try? Data(contentsOf: url),
              let animation = try? LottieAnimation.from(data: data) else {
            BearyLog.debug(tag: "BearyEmote", "load failed key=%@ dark=%@ reason=animation-parse-failed", key, dark ? "dark" : "light")
            return nil
        }
        // 审计 29 项：缓存预算计价——JSON 文件字节 × 解析后模型膨胀系数
        // （parsedModelCostMultiplier），不再直接以文件字节计。文件字节仍
        // 是计价的唯一实测输入（层数 / 关键帧量已体现在文件大小里，不另
        // 加按层计价，以免同一批字节重复计价）；系数本身是保守代理，
        // 实际峰值仍需 Instruments 测量、录屏不能证明释放。
        let fileSize = data.count
        let estimatedCost = fileSize * parsedModelCostMultiplier
        let endFrame = CGFloat(animation.endFrame)
        guard endFrame > 0 else {
            BearyLog.debug(tag: "BearyEmote", "load failed key=%@ dark=%@ reason=nonpositive-endFrame endFrame=%f", key, dark ? "dark" : "light", endFrame)
            return nil
        }
        // markers 缺失时的兜底：loop_start 缺失则从 0 循环，loop_end 缺失则循环到 op。
        var loopStart: CGFloat = 0
        var loopEnd: CGFloat = endFrame
        if let decoded = try? JSONDecoder().decode(EmoteMarkersFile.self, from: data),
           let markers = decoded.markers {
            if let startMarker = markers.first(where: { $0.cm == "loop_start" }) {
                loopStart = startMarker.tm
            }
            if let endMarker = markers.first(where: { $0.cm == "loop_end" }) {
                loopEnd = endMarker.tm
            }
        }
        if loopStart < 0 {
            loopStart = 0
        }
        if loopStart > endFrame {
            loopStart = endFrame
        }
        if loopEnd < loopStart {
            loopEnd = endFrame
        }
        if loopEnd > endFrame {
            loopEnd = endFrame
        }
        // G25：零长循环段（loopEnd <= loopStart，如两者同为 endFrame）不得
        // 以 .loop 播放——退化为循环整段 0…endFrame，并打日志。
        if loopEnd <= loopStart {
            BearyLog.debug(tag: "BearyEmote", "degenerate loop key=%@ dark=%@ loopStart=%f loopEnd=%f endFrame=%f; falling back to full-segment loop", key, dark ? "dark" : "light", loopStart, loopEnd, endFrame)
            loopStart = 0
            loopEnd = endFrame
        }
        // Approved festival packs supply a quiet representative frame for
        // static/Reduce Motion/inline rendering. Its complete loop stays intact.
        let recommendedStaticFrame = BearyText.festivalRecommendedStaticFrames[key].map { CGFloat($0) }
        return CachedEmote(animation: animation, loopStart: loopStart, loopEnd: loopEnd,
                           endFrame: endFrame, recommendedStaticFrame: recommendedStaticFrame,
                           estimatedCostBytes: estimatedCost)
    }

    /// 离窗静态渲染前，把填充色烘进模型值。
    ///
    /// 根因（深色模式节日表情只剩描边线框，用户 2026-11-17 上报）：
    /// Lottie 4.6.1 的 Core Animation 后端对静态（单帧）属性本应直接写模型值，
    /// 但它认定 `CAShapeLayer.fillColor` 的默认值是 nil，而实际默认值是
    /// 不透明黑；于是白/紫填充没写进模型，只挂了一个同值的 `CABasicAnimation`。
    /// `layer.render(in:)` 只读模型值、忽略动画，填充就按黑色画出——深色底上
    /// 隐形。描边不受影响（`strokeColor` 默认确为 nil，已直接写入模型）；
    /// 浅色版填充本就是黑色、与模型默认值相同，故浅色模式看不出问题。
    /// 全量 480 个 JSON 的填充色均为静态单帧，故只处理 `CABasicAnimation`
    /// 即可覆盖全部资产；动画组里包一层同值基础动画时也一并解开。
    /// 动画填充色（多帧）不在资产里出现，未覆盖也不回退——保持原样，不劣化。
    private static func bakeFillColors(into layer: CALayer) {
        if let shapeLayer = layer as? CAShapeLayer,
           let value = staticFillColorValue(of: shapeLayer) {
            // 直接用 KVC 写入：`toValue` 是 `Any?`，`as? CGColor` 会被编译器
            // 判为“向 CoreFoundation 类型的条件转换恒成功”而报错；KVC 不必转换。
            shapeLayer.setValue(value, forKey: "fillColor")
        }
        layer.sublayers?.forEach { bakeFillColors(into: $0) }
    }

    /// 从挂在 `fillColor` 键上的动画里取静态填充色的原始值；无动画或值为空时回 nil。
    private static func staticFillColorValue(of shapeLayer: CAShapeLayer) -> Any? {
        guard let animation = shapeLayer.animation(forKey: "fillColor") else { return nil }
        if let basic = animation as? CABasicAnimation {
            return basic.toValue
        }
        if let group = animation as? CAAnimationGroup {
            for sub in group.animations ?? [] {
                if let basic = sub as? CABasicAnimation,
                   let value = basic.toValue {
                    return value
                }
            }
        }
        return nil
    }

    /// Lottie 静态帧渲染（供无 PNG 的节日心情做内联附件图）：
    /// 用同一份模型缓存（cachedEmoteEntry，命中即零解析）；未命中时同步解析
    /// （节日 JSON 仅 10–40KB，一次解析在点按链路上可接受）；
    /// 取循环段末帧（与减动效静态帧同一落点 staticFrame），渲染进指定尺寸位图。
    /// 渲染结果按模型＋深浅＋尺寸进位图缓存，命中直接取位图，不再重复建视图、
    /// 渲染与扫 alpha（第 18 轮审计 34 项）。
    /// 真渲染只能在主线程（建 LottieAnimationView 并渲染图层）；缓存命中
    /// 任意线程可取（分享图后台渲染靠主线程预渲染进缓存）。
    /// 空白兜底：离窗渲染失败时 layer.render 可能产出全透明图，而
    /// UIGraphicsImageRenderer 恒返回非 nil 图、调用方无法分辨——全透明即判
    /// 渲染失败、回 nil，走调用方既有的记号文字兜底（inlineAttachment 回 nil
    /// 后正文显示 [mood:key] 原文），不让正文里留一段看不见的空白附件。
    public static func renderedStaticImage(for key: String, dark: Bool, size: CGSize) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let bitmapKey = staticImageCacheKey(for: key, dark: dark, size: size)
        // 缓存命中不限线程（hit/store 均持 cacheLock）：分享图在后台队列
        // 渲染，靠主线程预渲染进缓存后在这里取图；只有真渲染 Lottie
        // （建视图＋渲图层）才要求主线程，未命中且不在主线程回 nil。
        if let hit = staticImageCacheHit(for: bitmapKey) { return hit }
        guard Thread.isMainThread else { return nil }
        guard let cached = cachedEmoteEntry(for: key, dark: dark) else { return nil }
        let view = LottieAnimationView(animation: cached.animation)
        view.contentMode = .scaleAspectFit
        view.backgroundColor = .clear
        view.frame = CGRect(origin: .zero, size: size)
        view.currentFrame = cached.staticFrame
        view.layoutIfNeeded()
        // 离窗 render 只读模型值：先把 Lottie 未写入模型的填充色烘进去，
        // 否则深色版的白/紫填充会被画成黑色、在深色底上隐形（见 bakeFillColors）。
        bakeFillColors(into: view.layer)
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            guard let context = UIGraphicsGetCurrentContext() else { return }
            view.layer.render(in: context)
        }
        guard hasOpaquePixel(in: image) else { return nil }
        storeStaticImage(image, for: bitmapKey)
        return image
    }

    /// 渲染结果是否含任一可见像素：把图缩到 16×16 已知格式位图里扫一遍
    /// alpha 通道；全透明即空白。取样上下文建不出时不误判、放行原图。
    private static func hasOpaquePixel(in image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let probe = 16
        guard let context = CGContext(data: nil, width: probe, height: probe, bitsPerComponent: 8, bytesPerRow: probe * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: probe, height: probe))
        guard let data = context.data else { return true }
        let bytes = data.bindMemory(to: UInt8.self, capacity: probe * probe * 4)
        for i in 0..<(probe * probe) where bytes[i * 4 + 3] > 8 {
            return true
        }
        return false
    }
}

// MARK: - 内联心情表情动画覆盖层（编辑器 / 详情 / 卡片）

/// 正文/标题里 [mood:] 附件只画静态图（小熊 PNG／节日 Lottie
/// 静态帧），动画靠本覆盖层贴 BearyEmoteView 在附件矩形上播，与
/// BearyInlineGIFOverlay 同机制。宿主二选一：编辑器 UITextView（滚出
/// 可见区停播、滚回恢复）或详情/卡片 UILabel（整 label 一起显隐，
/// 复用/离屏由调用方 clear/setVisible）。覆盖视图不收触摸；减动效
/// 由 BearyEmoteView 自身处理（静帧）。
final class BearyInlineMoodOverlay {
    private weak var textView: UITextView?
    private weak var label: UILabel?
    private var views: [String: BearyEmoteView] = [:]
    private var dark: Bool?
    private var visible = true
    private var lastLabelSignature = ""

    func attach(to textView: UITextView, dark: Bool) {
        if self.textView !== textView || self.dark != dark {
            clear()
            self.textView = textView
            self.label = nil
            self.dark = dark
        }
        update()
    }

    /// 绑 UILabel（详情/卡片正文与标题）；宽变/文本重建/深浅切换后
    /// 重复调，签名未变时内部短路（layoutSubviews 每帧调也不重算）。
    func attach(to label: UILabel, dark: Bool) {
        if self.label !== label || self.dark != dark {
            clear()
            self.label = label
            self.textView = nil
            self.dark = dark
        }
        update()
    }

    func clear() {
        for view in views.values {
            view.stop()
            view.removeFromSuperview()
        }
        views.removeAll()
        lastLabelSignature = ""
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if visible {
            updateVisibility()
        } else {
            for view in views.values { view.stop() }
        }
    }

    func update() {
        if label != nil {
            updateLabel()
            return
        }
        if let textView = textView {
            BearyInlineAttachmentHider.hideStaticImages(in: textView, attribute: BearyText.inlineMoodKeyAttribute)
        }
        guard let textView = textView, let attributed = textView.attributedText,
              attributed.length > 0, textView.bounds.width > 0 else {
            clear()
            return
        }
        let layout = textView.layoutManager
        let container = textView.textContainer
        let inset = textView.textContainerInset
        var seen: Set<String> = []
        var occurrence: [String: Int] = [:]
        // 逐字扫：enumerateAttribute 会把相邻同 key 合并成一段，两个
        // 相同表情挨着会算成双宽矩形只剩一个；id 按同 key 出现序编，
        // 前文增删移位时复用同一视图、不重建 Lottie。
        var index = 0
        while index < attributed.length {
            var effective = NSRange(location: index, length: 0)
            let value = attributed.attribute(BearyText.inlineMoodKeyAttribute, at: index, effectiveRange: &effective)
            guard let key = value as? String, !key.isEmpty else {
                index = max(effective.location + effective.length, index + 1)
                continue
            }
            let range = NSRange(location: index, length: 1)
            index += 1
            let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { continue }
            var rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
            rect = rect.offsetBy(dx: inset.left, dy: inset.top)
            guard rect.width > 0, rect.height > 0 else { continue }
            // 附件图是正方形（字号×1.875），行片段矩形更高：按宽取方、
            // 垂直居中，与静态附件图重合。
            let side = rect.width
            let frame = CGRect(x: rect.minX, y: rect.midY - side / 2, width: side, height: side)
            let nth = occurrence[key, default: 0]
            occurrence[key] = nth + 1
            let id = "\(key)#\(nth)"
            seen.insert(id)
            if let view = views[id] {
                if view.frame != frame { view.frame = frame }
                textView.bringSubviewToFront(view)
                continue
            }
            let view = BearyEmoteView(key: key, animated: true)
            view.isUserInteractionEnabled = false
            view.frame = frame
            textView.addSubview(view)
            views[id] = view
        }
        for (id, view) in views where seen.contains(id) == false {
            view.stop()
            view.removeFromSuperview()
            views.removeValue(forKey: id)
        }
        updateVisibility()
    }

    /// UILabel 宿主版 update：label 无公开 layoutManager，自建
    /// NSTextStorage 按 label 实际排版（宽/行数/截断）算附件矩形，
    /// 与 BearyInlineGIFOverlay 的 label 版同口径；折叠行外、截断掉
    /// 的表情不贴。签名（文本/宽/行数/深浅）未变直接返回。
    private func updateLabel() {
        if let label = label {
            BearyInlineAttachmentHider.hideStaticImages(in: label, attribute: BearyText.inlineMoodKeyAttribute)
        }
        guard let label = label, let attributed = label.attributedText,
              attributed.length > 0, label.bounds.width > 0 else {
            clear()
            return
        }
        let signature = "\(attributed.string.hashValue)#\(label.bounds.width)#\(label.bounds.height)#\(label.numberOfLines)#\(label.font.pointSize)#\(dark == true)"
        if signature == lastLabelSignature { return }
        lastLabelSignature = signature
        let storage = NSTextStorage(attributedString: attributed)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = label.numberOfLines
        container.lineBreakMode = label.lineBreakMode
        layout.addTextContainer(container)
        let textRect = label.textRect(forBounds: label.bounds, limitedToNumberOfLines: label.numberOfLines)
        var seen: Set<String> = []
        var occurrence: [String: Int] = [:]
        var index = 0
        while index < attributed.length {
            var effective = NSRange(location: index, length: 0)
            let value = attributed.attribute(BearyText.inlineMoodKeyAttribute, at: index, effectiveRange: &effective)
            guard let key = value as? String, !key.isEmpty else {
                index = max(effective.location + effective.length, index + 1)
                continue
            }
            let range = NSRange(location: index, length: 1)
            index += 1
            let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { continue }
            var rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
            rect = rect.offsetBy(dx: textRect.origin.x, dy: textRect.origin.y)
            guard rect.width > 0, rect.height > 0, textRect.intersects(rect) else { continue }
            let side = rect.width
            let frame = CGRect(x: rect.minX, y: rect.midY - side / 2, width: side, height: side)
            let nth = occurrence[key, default: 0]
            occurrence[key] = nth + 1
            let id = "\(key)#\(nth)"
            seen.insert(id)
            if let view = views[id] {
                if view.frame != frame { view.frame = frame }
                continue
            }
            let view = BearyEmoteView(key: key, animated: true)
            view.isUserInteractionEnabled = false
            view.frame = frame
            label.addSubview(view)
            views[id] = view
        }
        for (id, view) in views where seen.contains(id) == false {
            view.stop()
            view.removeFromSuperview()
            views.removeValue(forKey: id)
        }
        updateVisibility()
    }

    /// 滚动时刷：可见区内播、区外停；顺带置顶（UITextView 内部画布
    /// 布局后可能盖住覆盖层，静态附件图不透明会遮住动画）。
    /// UILabel 宿主整 label 一起显隐：visible 时全播、否则全停。
    func updateVisibility() {
        if label != nil {
            for view in views.values {
                if visible {
                    if !view.isPlayingNow { view.play() }
                } else if view.isPlayingNow {
                    view.stop()
                }
            }
            return
        }
        guard let textView = textView else { return }
        let visibleRect = CGRect(origin: textView.contentOffset, size: textView.bounds.size).insetBy(dx: 0, dy: -80)
        for view in views.values {
            textView.bringSubviewToFront(view)
            if visible && visibleRect.intersects(view.frame) {
                if !view.isPlayingNow { view.play() }
            } else if view.isPlayingNow {
                view.stop()
            }
        }
    }
}
