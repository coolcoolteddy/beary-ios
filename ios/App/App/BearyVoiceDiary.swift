import CryptoKit
import UIKit
import AVFoundation

// ===== 语音日记 App 端（录音＋播放，不转录）=====
// 口径（Li 2026-12-08 定）：只需要一个录音功能，不要搞复杂。
// 两个来源：① App 内直接录；② 手机其他 App 里的录音文件导进来
// （系统文件选择器，见编辑器 didTapVoice）。
// 不做转录（Li 同日改定），不引 WhisperKit、不接 SpeechAnalyzer。
// 音频落语音库 beary_voice_<uid>/：草稿期文件名 <voiceId>.<ext>，
// 发布成功后改名 <entryId>.<ext>；录音直接写语音库（不经 tmp），
// 起录先落引用 sidecar（<voiceId>.recording.json），杀 App／崩溃后
// 启动扫孤儿恢复成草稿（见 BearyVoiceRecovery）。发布／编辑时音频
// 字节按 sha256 进媒体缓存、Entry.voiceKey 引用，三路同步按哈希
// 搬字节（WebDAV media/<sha>、iCloud voice0 asset、LAN 随条目
// JSON＋媒体会话）；语音库文件仍是本机播放副本。
// 录音／播放 UI 参考 ElevenLabs UI（github.com/elevenlabs/ui，MIT，
// shadcn/ui 之上的音频组件库；React/Next.js 代码装不进原生 UIKit，
// 只借交互与结构）：录音行按 VoiceButton 的五态状态机做
// （idle / recording / processing / success / error，录音时实时
// 波形、成功／失败自动给反馈；idle 态就是工具栏的麦克风钮），
// 播放行按 Audio Player 的结构做（播放钮＋进度条＋时长，播放态由
// 播放行内部集中管、编辑器与详情页共用，不各自管态——对应它
// provider 集中管态的做法）。3D Orb 不用，跟 Beary 不搭。
// Li 2026-12-08 定按干净预览做：录音条贴在工具栏下方（红点＋
// 计时 00:12＋实时波形＋完成钮）；播放行是黑色圆形播放钮＋录音名＋
// 进度条＋左右时长。视觉按 Beary 的干净版来：暖纸底、墨色、系统字体、
// 精确布局，不要手绘涂鸦风；手绘只留图标本身。波形只做最简的电平条
// （真麦克风电平驱动），不做完整波形渲染。

/// 语音日记草稿项 BearyDraftVoiceItem 定义在 BearyDraftFiles.swift（与
/// BearyDraftVideoItem 同款）：BearyDraftFiles.swift 进测试 target 编译，
/// 本文件不进，模型放那边测试 target 才认得出（2026-12-08 v1 PR CI 实证：
/// 放这边时测试 target 报 cannot find type 'BearyDraftVoiceItem' in scope，
/// BearyDraft 跟着丢 Codable）。

/// 语音库：本地只存（Application Support/beary_voice_<uid>/），
/// 与草稿图片目录同款分桶口径；文件只由本文件与编辑器读写，
/// 草稿清扫与发布中心都不碰这里（发布成功后改名，不删除）。
enum BearyVoiceStore {
    /// 导入支持的扩展名（AVAudioPlayer 能播的常见音频格式；
    /// 文件选择器另有 UTType.audio 一道关）。
    static let supportedExtensions: Set<String> = ["m4a", "mp3", "wav", "aac", "caf", "aiff", "flac"]

    /// 语音库目录（不存在即建；账号为 nil 时返回 nil）。
    static func directory(forAccount accountId: Int?) -> URL? {
        guard let accountId = accountId,
              let base = FileManager.appSupportDirectory else { return nil }
        let dir = base.appendingPathComponent("beary_voice_-1", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
        return dir
    }

    /// entryId 只留字母／数字／-／_，其余字符换成 -（与
    /// BearyDraftStore.editCheckpointFileURL 同款口径，防路径穿越）。
    static func sanitizedId(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var safe = ""
        for scalar in id.unicodeScalars {
            safe.append(allowed.contains(scalar) ? Character(scalar) : "-")
        }
        return safe
    }

    /// 草稿期录音文件 URL：<voiceId>.<ext>。
    static func fileURL(forVoiceId voiceId: String, fileExtension ext: String, accountId: Int?) -> URL? {
        guard let dir = directory(forAccount: accountId) else { return nil }
        return dir.appendingPathComponent("\(voiceId).\(ext)")
    }

    /// 已发布篇的录音文件 URL：按 <entryId>.* 扫目录找（扩展名跟导入源文件走，
    /// 不固定 m4a）；文件不存在返回 nil，调用方按无录音处理。
    static func audioURL(forEntryId entryId: String, accountId: Int?) -> URL? {
        guard let dir = directory(forAccount: accountId) else { return nil }
        let stem = sanitizedId(entryId)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        for name in names where name.hasPrefix(stem + ".") {
            let ext = (name as NSString).pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { continue }
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            return url
        }
        return nil
    }

    /// 录音文件落库：tmp 里的录音拷进语音库，文件名 <voiceId>.m4a；
    /// 成功返回 voiceId，失败返回 nil（调用方按保存失败处理）。
    static func saveRecording(tmpURL: URL, accountId: Int?) -> String? {
        let voiceId = UUID().uuidString
        guard let url = fileURL(forVoiceId: voiceId, fileExtension: "m4a", accountId: accountId) else { return nil }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.copyItem(at: tmpURL, to: url)
            return voiceId
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// 导入音频落库：源文件拷进语音库，文件名 <voiceId>.<源扩展名>；
    /// 成功返回 (voiceId, ext)，失败返回 nil。
    static func importAudio(from sourceURL: URL, accountId: Int?) -> (voiceId: String, fileExtension: String)? {
        let ext = sourceURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { return nil }
        let voiceId = UUID().uuidString
        guard let url = fileURL(forVoiceId: voiceId, fileExtension: ext, accountId: accountId) else { return nil }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.copyItem(at: sourceURL, to: url)
            // 引用先落：草稿保存前被杀，启动清扫凭 sidecar 恢复。
            writeRecordingReference(voiceId: voiceId, accountId: accountId)
            return (voiceId, ext)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// 发布成功后改名：<voiceId>.<ext> → <entryId>.<ext>（目标已存在先删，
    /// 即重录覆盖旧录音；只写本地，不动服务端与 Entry）。
    /// 失败返回 false（调用方不拦发布，录音仍按 voiceId 留着，下次打开
    /// 编辑器时草稿里无引用、文件成孤儿，不谎称已归属）。
    @discardableResult
    static func adopt(voiceId: String, toEntryId entryId: String, accountId: Int?) -> Bool {
        guard let dir = directory(forAccount: accountId) else { return false }
        let stem = sanitizedId(entryId)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return false }
        guard let sourceName = names.first(where: { $0.hasPrefix(voiceId + ".") }) else { return false }
        let sourceURL = dir.appendingPathComponent(sourceName)
        let ext = (sourceName as NSString).pathExtension
        let destURL = dir.appendingPathComponent("\(stem).\(ext)")
        do {
            if sourceURL == destURL { return true }
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: sourceURL, to: destURL)
            clearRecordingReference(voiceId: voiceId, accountId: accountId)
            return true
        } catch {
            return false
        }
    }

    /// 删已发布篇的录音（编辑态移除后 PUT 成功时调）。
    static func deleteVoice(forEntryId entryId: String, accountId: Int?) {
        guard let url = audioURL(forEntryId: entryId, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 删草稿期录音（移除录音／录音太短丢弃时调）。
    static func deleteVoiceId(_ voiceId: String, accountId: Int?) {
        guard let dir = directory(forAccount: accountId),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix(voiceId + ".") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        clearRecordingReference(voiceId: voiceId, accountId: accountId)
    }

    /// 音频时长（秒）：AVAudioPlayer 只读文件头，不解码整文件；
    /// 读不到返回 nil（调用方按失败处理）。
    static func duration(of url: URL) -> TimeInterval? {
        guard let player = try? AVAudioPlayer(contentsOf: url),
              player.duration.isFinite, player.duration > 0 else { return nil }
        return player.duration
    }

    /// 引用 sidecar 文件名后缀：起录／导入落库时先写，草稿引用
    /// 落盘后由启动清扫删除；无草稿引用的 sidecar 即孤儿录音。
    static let recordingReferenceSuffix = ".recording.json"

    static func recordingReferenceURL(voiceId: String, accountId: Int?) -> URL? {
        guard let dir = directory(forAccount: accountId) else { return nil }
        return dir.appendingPathComponent(voiceId + recordingReferenceSuffix)
    }

    /// 落引用 sidecar（voiceId＋创建时间）；失败返回 false。
    @discardableResult
    static func writeRecordingReference(voiceId: String, accountId: Int?) -> Bool {
        guard let url = recordingReferenceURL(voiceId: voiceId, accountId: accountId) else { return false }
        let payload: [String: Any] = [
            "voiceId": voiceId,
            "createdAtMs": Int(Date().timeIntervalSince1970 * 1000),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    static func clearRecordingReference(voiceId: String, accountId: Int?) {
        guard let url = recordingReferenceURL(voiceId: voiceId, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 起录落点：新 voiceId、语音库内 <voiceId>.m4a、先落引用
    /// sidecar 再回 URL——录音从第一帧起就在语音库，进程被杀
    /// 也有文件＋引用可恢复，不再经 tmp 中转。
    static func beginRecordingFile(accountId: Int?) -> (voiceId: String, url: URL)? {
        let voiceId = UUID().uuidString
        guard let url = fileURL(forVoiceId: voiceId, fileExtension: "m4a", accountId: accountId),
              writeRecordingReference(voiceId: voiceId, accountId: accountId) else { return nil }
        return (voiceId, url)
    }

    /// 已发布篇播放落点：语音库 <entryId>.* 优先；没有时按
    /// Entry.voiceKey 从媒体缓存物化回语音库（对端同步来的
    /// 录音在本机只有哈希字节），扩展名跟 voiceFileExtension。
    static func audioURL(for entry: Entry, accountId: Int?) -> URL? {
        guard let entryId = entry.id, !entryId.isEmpty else { return nil }
        if let url = audioURL(forEntryId: entryId, accountId: accountId) { return url }
        guard let voiceKey = entry.voiceKey,
              BearyCloudKitSync.isContentHash(voiceKey),
              let cached = BearyCloudKitSync.localMediaFileURL(forKey: voiceKey),
              let dir = directory(forAccount: accountId) else { return nil }
        let ext = (entry.voiceFileExtension ?? "m4a").lowercased()
        guard supportedExtensions.contains(ext) else { return nil }
        let dest = dir.appendingPathComponent("\(sanitizedId(entryId)).\(ext)")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: cached, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    /// 时长文案：mm:ss（00:12；录音计时与播放行左右时长同款，
    /// 与视频的 m:ss 不是同一口径，见干净预览）。
    static func formattedRecordingTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// 录音器：AVAudioRecorder，AAC m4a，44.1kHz 单声道 64kbps
/// （一分钟约 0.5MB；不设时长上限，Li 未定）。
/// 录音直接落进语音库（文件名 <voiceId>.m4a），停表即成稿；
/// 录音太短（<1 秒）或失败时文件删掉，不建项。
final class BearyVoiceRecorder: NSObject {
    enum Failure: Error {
        /// 麦克风权限被拒。
        case permissionDenied
        /// 音频会话配不起来。
        case sessionFailed
        /// 录音器起不来。
        case startFailed
        /// 录音太短（<1 秒），已丢弃。
        case tooShort
        /// 保存失败。
        case saveFailed
    }

    private(set) var isRecording = false
    /// 录音中每帧回一次（60fps 平滑电平）（已录时长，麦克风电平 0...1，主线程；
    /// 调用方刷录音行时长与波形条）。
    var onElapsed: ((TimeInterval, Float) -> Void)?
    /// 停表回调（主线程）：成功即 (voiceId, duration 秒数)，失败即原因。
    var onFinish: ((Result<(voiceId: String, duration: Int), Failure>) -> Void)?

    private var recorder: AVAudioRecorder?
    private var startDate: Date?
    private var accountId: Int?
    /// 本次录音的 voiceId（起录时在语音库定下，停表直接回它）。
    private var recordingVoiceId: String?
    private var displayLink: CADisplayLink?
    private var smoothedLevel: Float = 0
    private var lastTick: CFTimeInterval = 0
    private var interruptionObserver: NSObjectProtocol?
    private var finished = false

    deinit {
        displayLink?.invalidate()
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        // 析构即停录（编辑器中途退出时麦克风不一直开着）；不调 onFinish。
        // 文件已在语音库＋引用 sidecar 在，启动清扫会恢复成草稿，
        // 不在这里删（与杀 App 同款恢复路径）。
        recorder?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 开始录音：先要麦克风权限（被拒即 permissionDenied），再配会话起录。
    /// 回调在主线程。
    func start(accountId: Int?) {
        guard !isRecording else { return }
        self.accountId = accountId
        finished = false
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .denied:
            DispatchQueue.main.async { self.onFinish?(.failure(.permissionDenied)) }
            return
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    guard !self.finished else { return }
                    if granted {
                        self.beginRecording()
                    } else {
                        self.onFinish?(.failure(.permissionDenied))
                    }
                }
            }
            return
        case .granted:
            beginRecording()
        @unknown default:
            beginRecording()
        }
    }

    private func beginRecording() {
        guard !finished else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            DispatchQueue.main.async { self.onFinish?(.failure(.sessionFailed)) }
            return
        }
        // 直接写语音库：先落引用 sidecar 再起录，杀 App 也能恢复。
        guard let (voiceId, recordURL) = BearyVoiceStore.beginRecordingFile(accountId: accountId) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            DispatchQueue.main.async { self.onFinish?(.failure(.saveFailed)) }
            return
        }
        recordingVoiceId = voiceId
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        guard let recorder = try? AVAudioRecorder(url: recordURL, settings: settings) else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            DispatchQueue.main.async { self.onFinish?(.failure(.startFailed)) }
            return
        }
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            DispatchQueue.main.async { self.onFinish?(.failure(.startFailed)) }
            return
        }
        self.recorder = recorder
        startDate = Date()
        isRecording = true
        // 60fps 电平：dB 映射（-55...-6，pow 1.4）＋非对称 EMA
        // （攻击快 τ25ms、释放慢 τ120ms），不再 0.25 秒一跳。
        smoothedLevel = 0
        lastTick = 0
        let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
        // 来电／闹钟打断即收尾（已录的部分保留，不丢整段）。
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: typeValue) == .began else { return }
            self.stop()
        }
    }

    /// DisplayLink 弱引用代理，防 target 强引用让录音器永不析构。
    private final class WeakTarget {
        weak var owner: BearyVoiceRecorder?
        init(_ owner: BearyVoiceRecorder) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.meterTick(link) }
    }

    fileprivate func meterTick(_ link: CADisplayLink) {
        guard isRecording, let start = startDate, let recorder = recorder else { return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        let normalized = max(0, min(1, Float((power + 55) / 49)))
        let target = pow(normalized, 1.4)
        let dt = lastTick == 0 ? Float(1.0 / 60.0) : Float(min(0.05, link.timestamp - lastTick))
        lastTick = link.timestamp
        let tau: Float = target > smoothedLevel ? 0.025 : 0.12
        let alpha = 1 - exp(-dt / tau)
        smoothedLevel += (target - smoothedLevel) * alpha
        onElapsed?(Date().timeIntervalSince(start), smoothedLevel)
    }

    /// 停表：<1 秒即丢弃（tooShort），否则拷进语音库回 voiceId 与时长。
    /// 重复调只认第一次（打断与点停止撞上时不重复回调）。
    func stop() {
        guard isRecording, !finished else { return }
        finished = true
        displayLink?.invalidate()
        displayLink = nil
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        guard let recorder = recorder else {
            finishFailed(.startFailed)
            return
        }
        let elapsed = recorder.currentTime
        let recordURL = recorder.url
        recorder.stop()
        self.recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard let voiceId = recordingVoiceId else {
            DispatchQueue.main.async { self.onFinish?(.failure(.saveFailed)) }
            return
        }
        guard elapsed >= 1 else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            DispatchQueue.main.async { self.onFinish?(.failure(.tooShort)) }
            return
        }
        // 文件已在语音库；验可读时长才算成稿，引用 sidecar 留着
        // 等草稿引用落盘后由启动清扫删（中途被杀凭它恢复）。
        guard FileManager.default.fileExists(atPath: recordURL.path),
              BearyVoiceStore.duration(of: recordURL) != nil else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            DispatchQueue.main.async { self.onFinish?(.failure(.saveFailed)) }
            return
        }
        let duration = Int(elapsed.rounded())
        DispatchQueue.main.async { self.onFinish?(.success((voiceId: voiceId, duration: duration))) }
    }

    /// 取消录音：停表并删文件，不调 onFinish（调用方直接撤行）。
    func cancel() {
        // 权限未回时取消也要生效：finished 先置位，权限回调回来
        // beginRecording 见 finished 直接放弃，不 resurrect 录音。
        finished = true
        guard isRecording else { return }
        displayLink?.invalidate()
        displayLink = nil
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        if let recorder = recorder {
            recorder.stop()
            if let voiceId = recordingVoiceId {
                BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            }
        }
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func finishFailed(_ failure: Failure) {
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        DispatchQueue.main.async { self.onFinish?(.failure(failure)) }
    }
}

/// 波形条（录音实时电平与播放进度共用）：26 根圆角条自绘，
/// 不走 backgroundColor＋999 圆角的子视图堆叠——真机 143 录音条的
/// 红点/电平条与播放条的黑圆钮同为该写法、位置留白却不渲染
/// （2026-12-14 真机截图），自绘绕开该渲染路径，条高/颜色全在
/// draw 里算，深浅切换经 traitCollectionDidChange 重绘。
final class BearyVoiceWaveformView: UIView {
    /// 每根条的相对高 0...1（录音时是滚动电平历史，播放时是
    /// 按时长种子生成的确定性条高——本地文件不做波形分析，
    /// 条高只作进度载体，不冒充真实波形数据）。
    private var levels: [Float] = Array(repeating: 0, count: 26)
    /// 显示高（向 levels 插值，录音新柱长入不跳格）。
    private var displayed: [Float] = Array(repeating: 0, count: 26)
    private var sincePush: TimeInterval = 0
    /// 已播比例 0...1：该比例之前的条变橙（播放态）；录音态恒 0。
    private var playedFraction: Float = 0
    /// 录音态条色（墨色）；播放态未播段走灰、已播段走橙。
    private var isPlayback = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    /// 录音电平入队：新电平进最右、整体左移（滚动历史）。
    /// 每帧调（60fps）：新柱每 80ms 入队一根，其余帧只把显示高
    /// 向目标插值——电平已在录音器平滑，这里防柱高跳变。
    func pushLevel(_ level: Float) {
        isPlayback = false
        playedFraction = 0
        sincePush += 1.0 / 60.0
        if sincePush >= 0.08 {
            sincePush = 0
            levels.removeFirst()
            displayed.removeFirst()
            levels.append(max(0, min(1, level)))
            displayed.append(0)
        } else if !levels.isEmpty {
            levels[levels.count - 1] = max(levels[levels.count - 1], max(0, min(1, level)))
        }
        let step: Float = UIAccessibility.isReduceMotionEnabled ? 1 : 0.35
        for i in displayed.indices {
            displayed[i] += (levels[i] - displayed[i]) * step
        }
        setNeedsDisplay()
    }

    func resetLevels() {
        isPlayback = false
        playedFraction = 0
        levels = Array(repeating: 0, count: levels.count)
        displayed = levels
        sincePush = 0
        setNeedsDisplay()
    }

    /// 播放态条高：以时长为种子的确定性伪随机，同一录音每次一致。
    func configurePlayback(duration: TimeInterval) {
        isPlayback = true
        playedFraction = 0
        var seed = UInt64(max(1, Int(duration * 10))) &* 2654435761
        levels = (0..<levels.count).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let unit = Float((seed >> 33) % 1000) / 1000
            return 0.25 + unit * 0.75
        }
        displayed = levels
        setNeedsDisplay()
    }

    func setPlayedFraction(_ fraction: Float) {
        let clamped = max(0, min(1, fraction))
        guard abs(clamped - playedFraction) > 0.001 else { return }
        playedFraction = clamped
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, bounds.height > 0, !levels.isEmpty else { return }
        let count = CGFloat(levels.count)
        let barWidth: CGFloat = 2
        let spacing = max(2.5, (bounds.width - barWidth * count) / max(1, count - 1))
        let totalWidth = barWidth * count + spacing * (count - 1)
        let originX = (bounds.width - totalWidth) / 2
        let maxHeight = min(bounds.height, 22)
        func bars(color: UIColor) {
            color.setFill()
            var x = originX
            for level in displayed {
                let height = max(3, CGFloat(level) * maxHeight)
                let barRect = CGRect(x: x, y: (bounds.height - height) / 2, width: barWidth, height: height)
                UIBezierPath(roundedRect: barRect, cornerRadius: barWidth / 2).fill()
                x += barWidth + spacing
            }
        }
        if isPlayback {
            bars(color: BearyColors.alpha(BearyColors.gray, 0.45))
            // 已播段连续遮罩推进，不整柱跳色。
            if playedFraction > 0, let ctx = UIGraphicsGetCurrentContext() {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: originX, y: 0, width: totalWidth * CGFloat(playedFraction), height: bounds.height))
                bars(color: BearyColors.orange)
                ctx.restoreGState()
            }
        } else {
            bars(color: BearyColors.orange.withAlphaComponent(0.85))
        }
    }
}

/// 动态图标圆徽（录音麦克风／播放暂停共用）：圆走 CAShapeLayer
/// 自绘（精确半径、layout 时更新 path、trait 变化重解析动态色），
/// 图标是居中 UIImageView；不依赖 backgroundColor＋999 圆角渲染
/// （真机 143 黑圆钮不渲染，见波形条注释）。
final class BearyVoiceIconBadgeView: UIView {
    private let circleLayer = CAShapeLayer()
    private let iconView = UIImageView()
    private var fillColor: UIColor
    private var iconTint: UIColor

    init(fillColor: UIColor, iconTint: UIColor, iconName: String) {
        self.fillColor = fillColor
        self.iconTint = iconTint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.addSublayer(circleLayer)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.image = UIImage(named: iconName)
        iconView.tintColor = iconTint
        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5),
            iconView.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.5),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        circleLayer.frame = bounds
        circleLayer.path = UIBezierPath(ovalIn: bounds).cgPath
        circleLayer.fillColor = fillColor.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        iconView.tintColor = iconTint
        setNeedsLayout()
    }

    /// 换图标（播放↔暂停）：交叉淡化＋缩放形变，减动效直切；
    /// beginFromCurrentState 防连点时旧动画覆盖新态。
    func setIcon(_ name: String, animated: Bool) {
        guard iconView.image != UIImage(named: name) else { return }
        iconView.image = UIImage(named: name)
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            iconView.transform = .identity
            iconView.alpha = 1
            return
        }
        iconView.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        iconView.alpha = 0.3
        UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.iconView.transform = .identity
            self.iconView.alpha = 1
        }
    }
}

/// 录音条（VoiceButton 五态状态机，见文件头注释；Li 2026-12-08 定按
/// 干净预览做，2026-12-14 补动态图标与波形）：贴在工具栏下方
/// （见编辑器 setVoiceRecordingBarVisible）。
/// idle 态是工具栏的麦克风钮（不在本行里）；本行只管
/// recording（录音中：橙色轻底麦克风图标随电平微缩放＋计时＋26 根
/// 滚动波形＋取消/完成）、processing（停表后保存中：转圈）、
/// success（已保存：对勾，短暂显示后调用方自动换成播放行）、
/// error（失败：红字＋重试钮）。
/// 仓库无录音 Lottie 动态图标资产，动态走代码：麦克风徽随实时
/// 电平缩放、波形条滚动电平历史（减动效徽静止、波形照常更新数据）。
final class BearyVoiceRecordingView: UIView {
    /// 录音行状态（idle 在工具栏钮上，不进本行）。
    enum State {
        case recording
        case processing
        case success
        case error
    }

    private let cancelButton = BearyHit44Button(type: .custom)
    private let micBadge = BearyVoiceIconBadgeView(fillColor: BearyColors.orange.withAlphaComponent(0.12), iconTint: BearyColors.deepOrangeText, iconName: "icon_mic")
    private let elapsedLabel = UILabel()
    private let waveformView = BearyVoiceWaveformView()
    private let doneButton = BearyHit44Button(type: .system)
    private let recordingStack = UIStackView()
    private let statusStack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusIconView = UIImageView()
    private let statusLabel = UILabel()
    private let retryButton = BearyHit44Button(type: .system)
    private var currentState: State = .recording

    /// 点完成时调（调用方停录音器）。
    var onDone: (() -> Void)?
    /// 点取消时调（调用方取消录音器并收条，不建项）。
    var onCancel: (() -> Void)?
    /// error 态点重试时调（调用方重开录音）。
    var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        layer.cornerRadius = BearyCorners.single
        backgroundColor = BearyColors.surface2
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.setImage(UIImage(named: "icon_close"), for: .normal)
        cancelButton.tintColor = BearyColors.ink
        cancelButton.accessibilityLabel = NSLocalizedString("common.cancel", comment: "")
        cancelButton.addTarget(self, action: #selector(didTapCancel), for: .touchUpInside)
        cancelButton.bearyAddPressFeedback()
        elapsedLabel.translatesAutoresizingMaskIntoConstraints = false
        elapsedLabel.font = BearyDynamicType.secondaryFont()
        elapsedLabel.adjustsFontForContentSizeCategory = true
        elapsedLabel.textColor = BearyColors.ink
        elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        waveformView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        waveformView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.setTitle(NSLocalizedString("composer.voice.done", comment: ""), for: .normal)
        doneButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        doneButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        doneButton.titleLabel?.adjustsFontForContentSizeCategory = true
        doneButton.accessibilityLabel = NSLocalizedString("composer.voice.done", comment: "")
        doneButton.addTarget(self, action: #selector(didTapDone), for: .touchUpInside)
        doneButton.bearyAddPressFeedback()
        doneButton.setContentHuggingPriority(.required, for: .horizontal)
        doneButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        recordingStack.translatesAutoresizingMaskIntoConstraints = false
        recordingStack.axis = .horizontal
        recordingStack.spacing = BearySpace.sm
        recordingStack.alignment = .center
        recordingStack.addArrangedSubview(cancelButton)
        recordingStack.addArrangedSubview(micBadge)
        recordingStack.addArrangedSubview(elapsedLabel)
        recordingStack.addArrangedSubview(waveformView)
        recordingStack.addArrangedSubview(doneButton)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = BearyColors.ink
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusIconView.contentMode = .scaleAspectFit
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.secondaryFont()
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0
        statusLabel.textColor = BearyColors.ink
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("composer.voice.retry", comment: ""), for: .normal)
        retryButton.setTitleColor(BearyColors.ink, for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.accessibilityLabel = NSLocalizedString("composer.voice.retry", comment: "")
        retryButton.addTarget(self, action: #selector(didTapRetry), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusStack.axis = .horizontal
        statusStack.spacing = BearySpace.sm
        statusStack.alignment = .center
        statusStack.addArrangedSubview(spinner)
        statusStack.addArrangedSubview(statusIconView)
        statusStack.addArrangedSubview(statusLabel)
        statusStack.addArrangedSubview(retryButton)
        addSubview(recordingStack)
        addSubview(statusStack)
        NSLayoutConstraint.activate([
            cancelButton.widthAnchor.constraint(equalToConstant: 44),
            cancelButton.heightAnchor.constraint(equalToConstant: 44),
            micBadge.widthAnchor.constraint(equalToConstant: 32),
            micBadge.heightAnchor.constraint(equalToConstant: 32),
            waveformView.heightAnchor.constraint(equalToConstant: 32),
            doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            recordingStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.sm),
            recordingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.sm),
            recordingStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            // UI 审查二轮第 29 项：语音条最小 56，栈上下各留 6 随字长高。
            recordingStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.tightGap),
            recordingStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.tightGap),
            statusIconView.widthAnchor.constraint(equalToConstant: 22),
            statusIconView.heightAnchor.constraint(equalToConstant: 22),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            statusStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.md),
            statusStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.sm),
            statusStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.tightGap),
            statusStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.tightGap),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
        ])
        isAccessibilityElement = true
        setState(.recording)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 切状态（VoiceButton 状态机）：processing 转圈、success 对勾、
    /// error 红字＋重试；切走 recording 即停麦克风徽缩放。
    func setState(_ state: State) {
        currentState = state
        micBadge.layer.removeAllAnimations()
        micBadge.transform = .identity
        switch state {
        case .recording:
            recordingStack.isHidden = false
            statusStack.isHidden = true
            elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(0)
            waveformView.resetLevels()
            accessibilityLabel = NSLocalizedString("composer.voice.recording", comment: "")
        case .processing:
            recordingStack.isHidden = true
            statusStack.isHidden = false
            spinner.isHidden = false
            spinner.startAnimating()
            statusIconView.isHidden = true
            retryButton.isHidden = true
            statusLabel.textColor = BearyColors.ink
            statusLabel.text = NSLocalizedString("composer.voice.save_in_progress", comment: "")
            accessibilityLabel = NSLocalizedString("composer.voice.save_in_progress", comment: "")
        case .success:
            recordingStack.isHidden = true
            statusStack.isHidden = false
            spinner.stopAnimating()
            spinner.isHidden = true
            statusIconView.isHidden = false
            statusIconView.image = UIImage(named: "icon_check_circle")
            statusIconView.tintColor = BearyColors.ink
            retryButton.isHidden = true
            statusLabel.textColor = BearyColors.ink
            statusLabel.text = NSLocalizedString("composer.voice.saved", comment: "")
            accessibilityLabel = NSLocalizedString("composer.voice.saved", comment: "")
        case .error:
            recordingStack.isHidden = true
            statusStack.isHidden = false
            spinner.stopAnimating()
            spinner.isHidden = true
            statusIconView.isHidden = false
            statusIconView.image = UIImage(named: "icon_alert_circle")
            statusIconView.tintColor = .systemRed
            retryButton.isHidden = false
            statusLabel.textColor = .systemRed
            statusLabel.text = NSLocalizedString("composer.voice.record_failed", comment: "")
            accessibilityLabel = NSLocalizedString("composer.voice.record_failed", comment: "")
        }
    }

    /// 录音中每帧刷一次：已录时长（00:12）＋波形滚动入新
    /// 电平＋麦克风徽随电平缩放（动态图标，减动效静止）。
    func updateElapsed(_ seconds: TimeInterval, level: Float) {
        guard currentState == .recording else { return }
        elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(seconds)
        waveformView.pushLevel(level)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let scale = 1 + CGFloat(max(0, min(1, level))) * 0.08
        micBadge.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    @objc private func didTapDone() {
        onDone?()
    }

    @objc private func didTapCancel() {
        onCancel?()
    }

    @objc private func didTapRetry() {
        onRetry?()
    }
}

/// 语音播放行（编辑器附件行与详情页共用，Audio Player 结构，见文件头注释；
/// Li 2026-12-08 定按干净预览做，2026-12-14 补动态图标与波形进度）：
/// 轻底圆形播放钮（播放/暂停动态形变切换）＋26 根波形（已播变橙）
/// ＋左右时长（当前在左、总时长在右，均 00:12）；播本地文件
/// （AVAudioPlayer）。播放态（播／停、进度、时长）集中在本行内部
/// 管理，编辑器与详情页共用同一组件、不各自管态。
/// 视觉按 Beary 的干净版来：轻底圆＋墨色官方手绘图标，深浅两档都对比正确；行底 surface2、墨色字、系统字体。
/// 圆与波形自绘，不走 backgroundColor＋999 圆角（真机 143 不渲染）。
final class BearyVoicePlayerView: UIView, AVAudioPlayerDelegate {
    // .custom 承接点按；圆与图标是子视图自绘（旧 .system 配置自绘
    // 与 999 圆角背景在真机都不渲染，2026-12-13/14 两次实证）。
    private let playButton = UIButton(type: .custom)
    private let playBadge = BearyVoiceIconBadgeView(fillColor: BearyColors.hov, iconTint: BearyColors.ink, iconName: "icon_play")
    private let waveformView = BearyVoiceWaveformView()
    private let currentLabel = UILabel()
    private let durationLabel = UILabel()
    private var player: AVAudioPlayer?
    private var duration: TimeInterval = 0
    private var progressTimer: Timer?
    private var isPlaying = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        layer.cornerRadius = BearyCorners.single
        backgroundColor = BearyColors.surface2
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.adjustsImageWhenHighlighted = false
        playButton.adjustsImageWhenDisabled = false
        playButton.accessibilityLabel = NSLocalizedString("composer.voice.play", comment: "")
        playButton.addTarget(self, action: #selector(didTapPlay), for: .touchUpInside)
        playButton.bearyAddPressFeedback()
        playButton.addSubview(playBadge)
        currentLabel.translatesAutoresizingMaskIntoConstraints = false
        currentLabel.font = BearyDynamicType.captionFont()
        currentLabel.adjustsFontForContentSizeCategory = true
        currentLabel.textColor = BearyColors.ink
        currentLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.font = BearyDynamicType.captionFont()
        durationLabel.adjustsFontForContentSizeCategory = true
        durationLabel.textColor = BearyColors.gray
        durationLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        // 两时间不贴：spacer 是唯一弹性项（低 hugging 吃余宽），
        // 两 label required 抗压/抗拉，窄宽时先塌 spacer、再保间距。
        let timeSpacer = UIView()
        timeSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        timeSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [currentLabel, durationLabel] {
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let timeStack = UIStackView(arrangedSubviews: [currentLabel, timeSpacer, durationLabel])
        timeStack.translatesAutoresizingMaskIntoConstraints = false
        timeStack.axis = .horizontal
        timeStack.alignment = .center
        timeStack.spacing = BearySpace.xs
        waveformView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        waveformView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let middleStack = UIStackView(arrangedSubviews: [waveformView, timeStack])
        middleStack.translatesAutoresizingMaskIntoConstraints = false
        middleStack.axis = .vertical
        middleStack.spacing = BearySpace.xs
        middleStack.alignment = .fill
        addSubview(playButton)
        addSubview(middleStack)
        NSLayoutConstraint.activate([
            playButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.md),
            playButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 44),
            playButton.heightAnchor.constraint(equalToConstant: 44),
            playBadge.leadingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: 4),
            playBadge.trailingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: -4),
            playBadge.topAnchor.constraint(equalTo: playButton.topAnchor, constant: 4),
            playBadge.bottomAnchor.constraint(equalTo: playButton.bottomAnchor, constant: -4),
            waveformView.heightAnchor.constraint(equalToConstant: 24),
            middleStack.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: BearySpace.md),
            middleStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.md),
            middleStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            // 第 29 项：播放条同口径最小 56，时间行大字号时随字长高。
            middleStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.tightGap),
            middleStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.tightGap),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
        ])
        isAccessibilityElement = true
        accessibilityLabel = NSLocalizedString("composer.voice.play", comment: "")
        // 默认隐藏：调用方 configure 时才显现；无录音时不占位。
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopPlayback()
    }

    /// 配本地录音文件＋录音名：成功返回 true 并显示；文件坏了返回 false
    /// （调用方按无录音处理，不留空行）。录音名只进无障碍文案，
    /// 行面按预览只留播放钮＋波形＋时长，不再单占一行。
    @discardableResult
    func configure(fileURL: URL, name: String) -> Bool {
        stopPlayback()
        guard let player = try? AVAudioPlayer(contentsOf: fileURL),
              player.duration.isFinite, player.duration > 0 else { return false }
        player.delegate = self
        player.prepareToPlay()
        self.player = player
        duration = player.duration
        durationLabel.text = BearyVoiceStore.formattedRecordingTime(duration)
        currentLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        waveformView.configurePlayback(duration: duration)
        setPlaying(false, animated: false)
        isHidden = false
        return true
    }

    /// 停播并回到开头（复用／离页时调；已弹出的播放不受影响，
    /// 本视图只播本地文件，不弹系统播放器）。
    func stopPlayback() {
        progressTimer?.invalidate()
        progressTimer = nil
        player?.stop()
        player?.currentTime = 0
        if isPlaying {
            setPlaying(false, animated: false)
        }
        waveformView.setPlayedFraction(0)
        currentLabel.text = BearyVoiceStore.formattedRecordingTime(0)
    }

    /// 复用清理：停播＋隐藏，调用方再配新文件。
    func clear() {
        stopPlayback()
        player = nil
        duration = 0
        isHidden = true
    }

    @objc private func didTapPlay() {
        guard let player = player else { return }
        if isPlaying {
            player.pause()
            setPlaying(false, animated: true)
            progressTimer?.invalidate()
            progressTimer = nil
        } else {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
                try AVAudioSession.sharedInstance().setActive(true)
            } catch {
                // 会话配不起来仍尝试播（AVAudioPlayer 不强制要求会话激活）。
            }
            if player.currentTime >= duration {
                player.currentTime = 0
            }
            guard player.play() else {
                setPlaying(false, animated: true)
                return
            }
            setPlaying(true, animated: true)
            progressTimer?.invalidate()
            progressTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                guard let self = self, let player = self.player, self.isPlaying else { return }
                self.currentLabel.text = BearyVoiceStore.formattedRecordingTime(player.currentTime)
                if self.duration > 0 {
                    self.waveformView.setPlayedFraction(Float(player.currentTime / self.duration))
                }
            }
        }
    }

    private func setPlaying(_ playing: Bool, animated: Bool) {
        isPlaying = playing
        playBadge.setIcon(playing ? "icon_pause" : "icon_play", animated: animated)
        playButton.accessibilityLabel = NSLocalizedString(playing ? "composer.voice.pause" : "composer.voice.play", comment: "")
        accessibilityLabel = NSLocalizedString(playing ? "composer.voice.pause" : "composer.voice.play", comment: "")
        accessibilityValue = BearyVoiceStore.formattedRecordingTime(player?.currentTime ?? 0)
    }

    // MARK: - AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        setPlaying(false, animated: true)
        progressTimer?.invalidate()
        progressTimer = nil
        player.currentTime = 0
        waveformView.setPlayedFraction(0)
        currentLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// MARK: - 启动孤儿恢复

/// 启动扫孤儿录音恢复（本地化批4支16）：录音直接写语音库＋引用
/// sidecar，进程被杀时文件与引用都在。启动后台扫全部
/// beary_voice_<uid>/ 的 sidecar 与旧版 tmp 残留
/// （旧 tmp 录音残留）：
/// - sidecar 的 voiceId 已被某篇草稿引用：只删 sidecar；
/// - 未被引用且音频可读、时长 >=1 秒：建一篇只有录音的恢复草稿
///   引用它，再删 sidecar（用户在草稿箱能找到，不静默丢）；
/// - 音频缺失／不可读／太短：文件与 sidecar 一并删。
/// 无 sidecar 的语音库文件不动（已发布篇的录音、老草稿录音都在
/// 其中，误删不可逆）。
enum BearyVoiceRecovery {

    static func runInBackground() {
        DispatchQueue.global(qos: .utility).async {
            recoverLegacyTmpRecordings()
            recoverOrphanReferences()
        }
    }

    /// 旧版 tmp 录音残留：有效则搬进当前账号语音库并建恢复草稿。
    private static func recoverLegacyTmpRecordings() {
        let tmp = FileManager.default.temporaryDirectory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: tmp.path) else { return }
        let accountId = BearyDraftStore.currentAccountId ?? -1
        for name in names where name.hasPrefix("beary-voice-" + "record-") && name.hasSuffix(".m4a") {
            let url = tmp.appendingPathComponent(name)
            defer { try? FileManager.default.removeItem(at: url) }
            guard let duration = BearyVoiceStore.duration(of: url), duration >= 1,
                  let voiceId = BearyVoiceStore.saveRecording(tmpURL: url, accountId: accountId) else {
                continue
            }
            if !makeRecoveryDraft(voiceId: voiceId, duration: Int(duration.rounded()),
                                  fileExtension: "m4a", accountId: accountId) {
                BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            }
        }
    }

    private static func recoverOrphanReferences() {
        guard let base = FileManager.appSupportDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        for name in names where name.hasPrefix("beary_voice_") {
            guard let accountId = Int(name.dropFirst("beary_voice_".count)) else { continue }
            recoverAccount(accountId: accountId)
        }
    }

    private static func recoverAccount(accountId: Int) {
        guard let dir = BearyVoiceStore.directory(forAccount: accountId),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let referenced = Set(BearyDraftStore.loadAll(forAccount: accountId)
            .compactMap { $0.voice?.voiceId })
        // 已发布篇的 voiceKey 哈希集合：发布成功但 adopt 前被杀时
        // sidecar 还在、草稿已删，凭哈希认出已归属，不重复建草稿。
        let publishedVoiceKeys = Set(
            (BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? [])
                .compactMap { $0.voiceKey })
        for name in names where name.hasSuffix(BearyVoiceStore.recordingReferenceSuffix) {
            let voiceId = String(name.dropLast(BearyVoiceStore.recordingReferenceSuffix.count))
            guard !voiceId.isEmpty else { continue }
            if referenced.contains(voiceId) {
                BearyVoiceStore.clearRecordingReference(voiceId: voiceId, accountId: accountId)
                continue
            }
            // 找同 voiceId 的音频文件（扩展名跟来源走）。
            let audioName = names.first {
                $0.hasPrefix(voiceId + ".")
                    && BearyVoiceStore.supportedExtensions.contains(
                        ($0 as NSString).pathExtension.lowercased())
            }
            guard let audioName,
                  let duration = BearyVoiceStore.duration(of: dir.appendingPathComponent(audioName)),
                  duration >= 1 else {
                BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
                continue
            }
            let ext = (audioName as NSString).pathExtension.lowercased()
            if let data = try? Data(contentsOf: dir.appendingPathComponent(audioName)),
               publishedVoiceKeys.contains(
                   SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()) {
                BearyVoiceStore.clearRecordingReference(voiceId: voiceId, accountId: accountId)
                continue
            }
            if makeRecoveryDraft(voiceId: voiceId, duration: Int(duration.rounded()),
                                 fileExtension: ext, accountId: accountId) {
                BearyVoiceStore.clearRecordingReference(voiceId: voiceId, accountId: accountId)
            }
            // 建草稿失败：sidecar 留着，下次启动重试，不删录音。
        }
    }

    private static func makeRecoveryDraft(voiceId: String, duration: Int,
                                          fileExtension: String, accountId: Int) -> Bool {
        let draft = BearyDraft(
            draftId: BearyDraftStore.newDraftId(),
            content: "",
            images: [],
            voice: BearyDraftVoiceItem(voiceId: voiceId, duration: duration,
                                       fileExtension: fileExtension),
            clientReq: BearyDraftStore.newClientReq(),
            updatedAt: Date().timeIntervalSince1970,
            weather: nil,
            recipientId: nil,
            recipientName: nil,
            recipientAvatar: nil,
            quoteId: nil,
            quoteAuthorName: nil,
            quoteAuthorAvatar: nil,
            quoteCreatedAt: nil,
            quoteContent: nil,
            quoteImages: [],
            quoteIsPublic: nil,
            quoteDeleted: false
        )
        return BearyDraftStore.save(draft, forAccount: accountId)
    }
}
