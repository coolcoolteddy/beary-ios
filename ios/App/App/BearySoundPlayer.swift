import AVFoundation
import UIKit

// MARK: - 音效播放器（2026-10-29 音效包接入，Li 定用助理代码合成版）
// 音频文件：App/Sounds/*.wav（本枚举 9 个，另 2 个 notif_* 归本地通知，Bundle.main Resources 平铺，
// 与 Lottie json 同款入包口径）；播放口径与 BearyHaptics 三件套同款：
// 音效只叠加在震动之上、绝不替代震动；不拿减动效门控（减动效只管视觉，
// 震动与音效照常给）；唯一门控是设置页“音效”开关 + 系统静音键。

/// 音效名 = Bundle 内 wav 文件名（不含扩展名）。
enum BearySound: String, CaseIterable {
    case fabPop = "fab_pop"
    case publishSuccess = "publish_success"
    case bookmarkTick = "bookmark_tick"
    case visibilityClick = "visibility_click"
    case emoteChirp = "emote_chirp"
    case deleteSwoosh = "delete_swoosh"
    case refuseBonk = "refuse_bonk"
    case loginChime = "login_chime"
    /// 同步条过拉（Li 2026-12-21 新造）：轻拉伸上滑音，非点按声。
    case syncStretch = "sync_stretch"
}

enum BearySoundPlayer {
    /// 设置页“音效”开关的 UserDefaults 键；默认开（无档位时读 true）。
    static let enabledDefaultsKey = "beary_sound_enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledDefaultsKey, defaultValue: true)
    }

    static func setEnabled(_ enabled: Bool) {
        if isEnabled != enabled {
            poolLock.lock()
            playbackGeneration &+= 1
            poolLock.unlock()
        }
        UserDefaults.standard.set(enabled, forKey: enabledDefaultsKey)
        BearySettingsSync.shared.noteLocalChange(key: enabledDefaultsKey)
    }

    /// 播放中实例持有：AVAudioPlayer 需强持有到播完，否则还没出声就被释放；
    /// 播完后按时长 + 0.1s 从播放列表移除并回池（见下方播放器池），
    /// 池满才丢弃，不长期无界增长。单音最长 0.4s，并发数极小。
    private static var activePlayers: [AVAudioPlayer] = []
    private static var sessionConfigured = false
    private static let sessionLock = NSLock()
    private enum SoundSuppression: Error { case microphoneBusy }

    private static var microphoneCategory: Bool {
        let category = AVAudioSession.sharedInstance().category
        return category == .playAndRecord || category == .record
    }

    // Serialize the background sound warm-up with the recorder's category
    // transition. Never keep the lock for the duration of the recording.
    static func activateRecordingSession() throws {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [])
        do {
            try session.setActive(true)
        } catch {
            try? session.setCategory(.ambient, options: [.mixWithOthers])
            throw error
        }
    }
    /// 打断监听是否已注册（随 ensureAudioSession 首次配置注册一次；静态持有 token 防注销）。
    private static var interruptionObserver: NSObjectProtocol?

    // MARK: - 播放器池（审计三轮第 25 项：原来 play 每次现建播放器）
    // 原问题：play 每次在调用线程（UI 操作即主线程）做 Bundle.main.url +
    // AVAudioPlayer(contentsOf:) + prepareToPlay，即每次播放都把文件 IO 与
    // 解码压在主线程关键路径上。改法：每音效一个小池复用 + 后台预热。
    // 不变项：音色、音量、触发点一律不变——同名文件、不改 volume/rate；
    // 命中池当即出声；未命中不再主线程同步建播放器，改后台建好后
    // 回主线程播放，过期（见 play）则不播、只回池，绝不排队延迟播放；
    // 门控不变：设置页“音效”开关 + .ambient（跟随静音键）+ mixWithOthers。
    /// 每音效空闲池上限：同音并发 burst 通常 ≤2，超出走后台建
    /// 播放器、就绪后符合新鲜度才播放（见 play 未命中路径），播完回池
    /// 时按上限丢弃多余。
    private static let maxPooledPerSound = 2
    /// 审计动效组：全部 9 音在启动或闲时预热解码（旧口径只预热 3 音，
    /// 其余音首次播放走主线程文件 IO）；预热只做后台解码，不改音色、
    /// 音量与触发点，门控仍是设置页开关 + .ambient + mixWithOthers。
    private static let prewarmSounds: [BearySound] = BearySound.allCases
    /// 空闲池：只在后台队列与主线程清理闭包之间共享，一律经 poolLock 访问。
    private static var pooledPlayers: [BearySound: [AVAudioPlayer]] = [:]
    /// 同音上次播放时刻（0.1s 节流用，只经 poolLock 访问；单调时钟 systemUptime，
    /// 不受系统时间回拨影响）。
    private static var lastPlayAt: [BearySound: TimeInterval] = [:]
    private static var prewarmScheduled = false
    private static let poolLock = NSLock()
    /// 后台串行队列：文件 IO + 解码（Bundle.url / AVAudioPlayer(contentsOf:) /
    /// prepareToPlay）只在这里做，绝不上主线程；播放调用本身只做取池 + play()。
    private static let poolQueue = DispatchQueue(label: "com.beary.soundPool", qos: .utility)

    /// 审计动效组：启动时调用（见 AppDelegate），后台解码全部 9 音；
    /// 与 play 内的 schedulePrewarmIfNeeded 共用一次门控，重复调用无额外开销。
    /// 第三轮审计 14：音效关闭时不排预热（门控在这里，任何调用点都安全）；
    /// 用户重新开启音效时由开关回调再调一次（一次门控尚未消耗，仍可调度）。
    static func prewarmAll() {
        guard isEnabled else { return }
        schedulePrewarmIfNeeded()
    }

    /// 导航转场抑制窗（2026-12-16 Li 报进出详情页有莫名音效）：详情页
    /// 本身无音效触发点，全仓 play 只在删除/写日记/登录/表情/拒绝/发布
    /// 成功等有意义事件；进出详情时来源页重入与转场手势可能间接触发
    /// 上述事件的延迟音，听着像导航音。转场开始时开窗，窗内 play 直接
    /// 丢弃（不排队补播），有意义事件在窗外照常响。
    private static var navigationSuppressUntil: TimeInterval = 0
    private static var navigationGeneration: UInt64 = 0
    private static var playbackGeneration: UInt64 = 0
    private static var foregroundAllowsPlayback = true

    /// Only short bookkeeping is protected by poolLock; no audio preparation or IO.
    private struct PlaybackRequest {
        let tappedAt: TimeInterval
        let navigationGeneration: UInt64
        let playbackGeneration: UInt64
    }

    // Register before admitting the first playback request. An inactive→active
    // round trip must not make an old asynchronous buffer eligible again.
    private static let playbackLifecycleObservers: [NSObjectProtocol] = [
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { _ in
            poolLock.lock()
            foregroundAllowsPlayback = false
            playbackGeneration &+= 1
            poolLock.unlock()
        },
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            poolLock.lock()
            foregroundAllowsPlayback = true
            poolLock.unlock()
        }
    ]

    static func suppressNavigationSounds(duration: TimeInterval = 0.6) {
        poolLock.lock()
        navigationSuppressUntil = max(navigationSuppressUntil, ProcessInfo.processInfo.systemUptime + duration)
        navigationGeneration &+= 1
        poolLock.unlock()
    }

    /// Caller holds poolLock. Success sounds retain their existing exemption.
    private static func allowsNavigationSound(_ sound: BearySound, now: TimeInterval,
                                              request: PlaybackRequest? = nil) -> Bool {
        switch sound {
        case .publishSuccess, .deleteSwoosh, .loginChime:
            return true
        default:
            return now >= navigationSuppressUntil
                && (request == nil || request?.navigationGeneration == navigationGeneration)
        }
    }

    private static func admitPlayback(_ sound: BearySound) -> PlaybackRequest? {
        poolLock.lock()
        defer { poolLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard foregroundAllowsPlayback, allowsNavigationSound(sound, now: now) else { return nil }
        // Preserve the existing same-sound 0.1s throttle.
        if let last = lastPlayAt[sound], now - last < 0.1 { return nil }
        lastPlayAt[sound] = now
        return PlaybackRequest(tappedAt: now, navigationGeneration: navigationGeneration,
                               playbackGeneration: playbackGeneration)
    }

    private static func isCurrentPlayback(_ request: PlaybackRequest, for sound: BearySound) -> Bool {
        guard isEnabled, UIApplication.shared.applicationState == .active else { return false }
        poolLock.lock()
        defer { poolLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        return foregroundAllowsPlayback && playbackGeneration == request.playbackGeneration
            && now - request.tappedAt < 0.5 && lastPlayAt[sound] == request.tappedAt
            && allowsNavigationSound(sound, now: now, request: request)
    }

    static func play(_ sound: BearySound) {
        _ = playbackLifecycleObservers
        guard isEnabled, UIApplication.shared.applicationState == .active, !microphoneCategory,
              let request = admitPlayback(sound) else { return }
        // 首次播放时顺带触发全部音效后台预热（只调度一次，本身极轻）。
        schedulePrewarmIfNeeded()
        do {
            try ensureAudioSession()
        } catch {
            // 音频播不出不影响业务：静默失败，不弹 toast、不记日志。
            return
        }
        // 命中池：零文件 IO、零解码，只有取池 + play()，调用保持轻。
        guard let pooled = takePooledPlayer(for: sound) else {
            // 审计第 21 项残留缺口：未命中（预热未完成 / 同音 burst 超池）
            // 时不再主线程同步 buildPlayer——点按主线程只调度后台建播放器
            // 就立即返回；建好后回主线程、符合新鲜度才播放，过期不播只回池。
            scheduleMissedSoundBuild(sound, request: request)
            return
        }
        pooled.currentTime = 0
        // 已解码数据仍在内存，prepareToPlay 只是内存侧就绪，不读文件。
        pooled.prepareToPlay()
        refillPoolIfEmpty(for: sound)
        startPlaying(pooled, for: sound, request: request)
    }

    /// 主线程播放已就绪播放器：强持有到播完，播完回池（池满丢弃）。
    private static func startPlaying(_ player: AVAudioPlayer, for sound: BearySound, request: PlaybackRequest) {
        guard !microphoneCategory, isCurrentPlayback(request, for: sound) else {
            returnPlayerToPool(player, for: sound)
            return
        }
        poolLock.lock()
        activePlayers.append(player)
        poolLock.unlock()
        player.play()
        let duration = player.duration
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.1) {
            poolLock.lock()
            activePlayers.removeAll { $0 === player }
            poolLock.unlock()
            returnPlayerToPool(player, for: sound)
        }
    }

    /// 未命中路径：后台取播放器，建好后回主线程播放；过期交互音不排队延迟播放。
    /// 未命中任务排在整批预热后面：真正执行时预热可能已把该音放进池，
    /// 先重取池、池里有就直接用，不再重复建播放器；池仍空才建。
    /// Both cached and newly built players use the same admission receipt:
    /// current foreground/settings generation, fresh/latest tap, and navigation gate.
    /// An invalid request only returns its decoded player to the existing pool.
    private static func scheduleMissedSoundBuild(_ sound: BearySound, request: PlaybackRequest) {
        poolQueue.async {
            guard let player = takePooledPlayer(for: sound) ?? buildPlayer(for: sound) else { return }
            DispatchQueue.main.async {
                guard !microphoneCategory, isCurrentPlayback(request, for: sound) else {
                    returnPlayerToPool(player, for: sound)
                    return
                }
                do {
                    try ensureAudioSession()
                } catch {
                    returnPlayerToPool(player, for: sound)
                    return
                }
                startPlaying(player, for: sound, request: request)
            }
        }
    }

    /// 音频会话：.ambient 跟随静音键（静音时不响），mixWithOthers 不打断
    /// 其他音频。语音录制（.playAndRecord）／回放（.playback）会改掉
    /// 全局会话类别且停录／停播只停用不还原类别——旧写法 sessionConfigured
    /// 一次性门控使此后音效一直留在不跟静音键的类别里。故每次播放都核
    /// 类别是否漂移，漂移才重设 .ambient；setActive 每次都走（已激活时
    /// 系统空操作），盖住语音停播停用会话后音效不再出声的窗口。
    /// 只做会话配置，无文件 IO，留在调用线程与旧行为一致。
    private static func ensureAudioSession() throws {
        // A failed or delayed sound is disposable; an active recording is not.
        guard sessionLock.try() else { throw SoundSuppression.microphoneBusy }
        defer { sessionLock.unlock() }
        guard !microphoneCategory else { throw SoundSuppression.microphoneBusy }
        let session = AVAudioSession.sharedInstance()
        if !sessionConfigured || session.category != .ambient
            || !session.categoryOptions.contains(.mixWithOthers) {
            try session.setCategory(.ambient, options: [.mixWithOthers])
        }
        try session.setActive(true)
        sessionConfigured = true
        observeInterruptionIfNeeded()
    }

    /// 语音录制／回放收尾统一还原：类别落回 .ambient（音效重新跟随
    /// 静音键）再停用会话并通知其他 App 恢复。语音各停录／停播／
    /// 暂停／失败路径共用，不再只 setActive(false) 留下漂移的类别。
    static func activateVoicePlaybackUnlessRecording() -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        guard !microphoneCategory else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            // Preserve the existing AVAudioPlayer fallback on non-recording routes.
        }
        return true
    }

    static func restoreAmbientSession(afterPlayback: Bool = false) {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if afterPlayback && microphoneCategory { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, options: [.mixWithOthers])
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 32 清单第 26 项：监听音频打断结束，打断结束即将会话复位（重设 .ambient +
    /// mixWithOthers 并 setActive），使打断后下一次音效不再静默。注册一次、常驻；
    /// 复位失败静默（不弹 toast、不记日志，与本文件失败口径一致）。
    /// 注意：.ambient + mixWithOthers 下系统可能已自动恢复会话，本改动届时为空操作——
    /// 属 Li 拍板接受的可能无用功，仅作防御。
    private static func observeInterruptionIfNeeded() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { notification in
            guard let info = notification.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: rawType) == .ended else { return }
            do {
                try ensureAudioSession()
            } catch {
                // 复位失败把门控打回未配置，下次播放 ensure 必重设类别，不永久静默。
                sessionLock.withLock { sessionConfigured = false }
            }
        }
    }

    /// 建播放器：Bundle 寻址 + 解码准备。只允许在后台队列（预热/补池/
    /// 未命中后台建）调用；点按主线程与池命中路径绝不经过这里。
    private static func buildPlayer(for sound: BearySound) -> AVAudioPlayer? {
        guard !microphoneCategory, let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "wav") else { return nil }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            return player
        } catch {
            // 音频播不出不影响业务：静默失败，不弹 toast、不记日志。
            return nil
        }
    }

    private static func takePooledPlayer(for sound: BearySound) -> AVAudioPlayer? {
        poolLock.lock()
        defer { poolLock.unlock() }
        guard var pool = pooledPlayers[sound], !pool.isEmpty else { return nil }
        let player = pool.removeLast()
        pooledPlayers[sound] = pool
        return player
    }

    private static func returnPlayerToPool(_ player: AVAudioPlayer, for sound: BearySound) {
        poolLock.lock()
        defer { poolLock.unlock() }
        guard (pooledPlayers[sound]?.count ?? 0) < maxPooledPerSound else { return }
        player.currentTime = 0
        pooledPlayers[sound, default: []].append(player)
    }

    /// 首次播放时调度一次：后台预热常用三音，每音 1 个备用。
    /// 正在播的那个播完也会回池，入池按上限丢弃多余，不会超池。
    private static func schedulePrewarmIfNeeded() {
        poolLock.lock()
        guard !prewarmScheduled else {
            poolLock.unlock()
            return
        }
        prewarmScheduled = true
        poolLock.unlock()
        poolQueue.async {
            // 预热先配会话：buildPlayer 的 prepareToPlay 可能先激活默认会话、
            // 打断其他 App 的音频；先走 ensureAudioSession（.ambient +
            // mixWithOthers，sessionConfigured 防重复配置），配不上就不预热，
            // 与播放路径静默失败口径一致。只改顺序，不改会话参数。
            do {
                try ensureAudioSession()
            } catch {
                return
            }
            for sound in prewarmSounds {
                poolLock.lock()
                let count = pooledPlayers[sound]?.count ?? 0
                poolLock.unlock()
                guard count < maxPooledPerSound else { continue }
                if let player = buildPlayer(for: sound) {
                    returnPlayerToPool(player, for: sound)
                }
            }
        }
    }

    /// 取走池里最后一个后，后台补 1 个备用，使下次播放仍命中池。
    private static func refillPoolIfEmpty(for sound: BearySound) {
        poolLock.lock()
        let isEmpty = pooledPlayers[sound]?.isEmpty ?? true
        poolLock.unlock()
        guard isEmpty else { return }
        poolQueue.async {
            if let player = buildPlayer(for: sound) {
                returnPlayerToPool(player, for: sound)
            }
        }
    }
}
