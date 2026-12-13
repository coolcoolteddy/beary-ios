import UIKit
import AVFoundation

// ===== 语音日记 App 端（录音＋播放，不转录）=====
// 口径（Li 2026-12-08 定）：只需要一个录音功能，不要搞复杂。
// 两个来源：① App 内直接录；② 手机其他 App 里的录音文件导进来
// （系统文件选择器，见编辑器 didTapVoice）。
// 不做转录（Li 同日改定），不引 WhisperKit、不接 SpeechAnalyzer。
// 音频只存本地：录音文件存在 beary_voice_<uid>/ 目录，
// 草稿期文件名 <voiceId>.<ext>，发布成功后改名 <entryId>.<ext>；
// 不同步到服务器／iCloud（同步是后一步，这次不做）。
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
        let dir = base.appendingPathComponent("beary_voice_\(accountId)", isDirectory: true)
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
    }

    /// 音频时长（秒）：AVAudioPlayer 只读文件头，不解码整文件；
    /// 读不到返回 nil（调用方按失败处理）。
    static func duration(of url: URL) -> TimeInterval? {
        guard let player = try? AVAudioPlayer(contentsOf: url),
              player.duration.isFinite, player.duration > 0 else { return nil }
        return player.duration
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
    /// 录音中每 0.25 秒回一次（已录时长，麦克风电平 0...1，主线程；
    /// 调用方刷录音行时长与波形条）。
    var onElapsed: ((TimeInterval, Float) -> Void)?
    /// 停表回调（主线程）：成功即 (voiceId, duration 秒数)，失败即原因。
    var onFinish: ((Result<(voiceId: String, duration: Int), Failure>) -> Void)?

    private var recorder: AVAudioRecorder?
    private var startDate: Date?
    private var accountId: Int?
    private var timer: Timer?
    private var interruptionObserver: NSObjectProtocol?
    private var finished = false

    deinit {
        timer?.invalidate()
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        // 析构即停录（编辑器中途退出时麦克风不一直开着）；不调 onFinish，
        // 未落盘的 tmp 录音由系统 tmp 清理，不进语音库。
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
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            DispatchQueue.main.async { self.onFinish?(.failure(.sessionFailed)) }
            return
        }
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-voice-record-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        guard let recorder = try? AVAudioRecorder(url: tmpURL, settings: settings) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            DispatchQueue.main.async { self.onFinish?(.failure(.startFailed)) }
            return
        }
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            DispatchQueue.main.async { self.onFinish?(.failure(.startFailed)) }
            return
        }
        self.recorder = recorder
        startDate = Date()
        isRecording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, self.isRecording, let start = self.startDate,
                  let recorder = self.recorder else { return }
            recorder.updateMeters()
            // 平均功率 -160...0 dB → 0...1 电平（-50 dB 以下当静音）。
            let power = recorder.averagePower(forChannel: 0)
            let level = max(0, min(1, Float((power + 50) / 50)))
            self.onElapsed?(Date().timeIntervalSince(start), level)
        }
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

    /// 停表：<1 秒即丢弃（tooShort），否则拷进语音库回 voiceId 与时长。
    /// 重复调只认第一次（打断与点停止撞上时不重复回调）。
    func stop() {
        guard isRecording, !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        guard let recorder = recorder else {
            finishFailed(.startFailed)
            return
        }
        let elapsed = recorder.currentTime
        let tmpURL = recorder.url
        recorder.stop()
        self.recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard elapsed >= 1 else {
            try? FileManager.default.removeItem(at: tmpURL)
            DispatchQueue.main.async { self.onFinish?(.failure(.tooShort)) }
            return
        }
        guard let voiceId = BearyVoiceStore.saveRecording(tmpURL: tmpURL, accountId: accountId) else {
            try? FileManager.default.removeItem(at: tmpURL)
            DispatchQueue.main.async { self.onFinish?(.failure(.saveFailed)) }
            return
        }
        try? FileManager.default.removeItem(at: tmpURL)
        let duration = Int(elapsed.rounded())
        DispatchQueue.main.async { self.onFinish?(.success((voiceId: voiceId, duration: duration))) }
    }

    /// 取消录音：停表并删文件，不调 onFinish（调用方直接撤行）。
    func cancel() {
        guard isRecording else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        if let recorder = recorder {
            let tmpURL = recorder.url
            recorder.stop()
            try? FileManager.default.removeItem(at: tmpURL)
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

/// 录音条（VoiceButton 五态状态机，见文件头注释；Li 2026-12-08 定按
/// 干净预览做）：贴在工具栏下方（见编辑器 setVoiceRecordingBarVisible）。
/// idle 态是工具栏的麦克风钮（不在本行里）；本行只管
/// recording（录音中：红点＋计时 00:12＋实时电平波形条＋完成钮）、
/// processing（停表后保存中：转圈）、success（已保存：对勾，
/// 短暂显示后调用方自动换成播放行）、error（失败：红字＋重试钮）。
/// 视觉按 Beary 的干净版来（墨色、暖纸底、系统字体、精确布局），
/// 不照搬库里的样式。波形条是最简的电平条：12 根细条的高度由真
/// 麦克风电平驱动（0.25 秒一刷），不是完整波形渲染。
final class BearyVoiceRecordingView: UIView {
    /// 录音行状态（idle 在工具栏钮上，不进本行）。
    enum State {
        case recording
        case processing
        case success
        case error
    }

    private let dotView = UIView()
    private let elapsedLabel = UILabel()
    private let levelStack = UIStackView()
    private var levelBarHeights: [NSLayoutConstraint] = []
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
    /// error 态点重试时调（调用方重开录音）。
    var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        layer.cornerRadius = BearyCorners.single
        backgroundColor = BearyColors.surface2
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.backgroundColor = .systemRed
        dotView.layer.cornerRadius = 999
        dotView.clipsToBounds = true
        elapsedLabel.translatesAutoresizingMaskIntoConstraints = false
        elapsedLabel.font = BearyDynamicType.secondaryFont()
        elapsedLabel.adjustsFontForContentSizeCategory = true
        elapsedLabel.textColor = BearyColors.ink
        elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        levelStack.translatesAutoresizingMaskIntoConstraints = false
        levelStack.axis = .horizontal
        levelStack.spacing = BearySpace.xs
        levelStack.alignment = .center
        for _ in 0..<12 {
            let bar = UIView()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.backgroundColor = BearyColors.ink.withAlphaComponent(0.6)
            bar.layer.cornerRadius = 999
            bar.clipsToBounds = true
            let height = bar.heightAnchor.constraint(equalToConstant: 4)
            levelStack.addArrangedSubview(bar)
            levelBarHeights.append(height)
            NSLayoutConstraint.activate([
                bar.widthAnchor.constraint(equalToConstant: 3),
                height,
            ])
        }
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.setTitle(NSLocalizedString("composer.voice.done", comment: ""), for: .normal)
        doneButton.setTitleColor(BearyColors.ink, for: .normal)
        doneButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        doneButton.titleLabel?.adjustsFontForContentSizeCategory = true
        doneButton.accessibilityLabel = NSLocalizedString("composer.voice.done", comment: "")
        doneButton.addTarget(self, action: #selector(didTapDone), for: .touchUpInside)
        doneButton.bearyAddPressFeedback()
        recordingStack.translatesAutoresizingMaskIntoConstraints = false
        recordingStack.axis = .horizontal
        recordingStack.spacing = BearySpace.sm
        recordingStack.alignment = .center
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        recordingStack.addArrangedSubview(dotView)
        recordingStack.addArrangedSubview(elapsedLabel)
        recordingStack.addArrangedSubview(levelStack)
        recordingStack.addArrangedSubview(spacer)
        recordingStack.addArrangedSubview(doneButton)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = BearyColors.ink
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusIconView.contentMode = .scaleAspectFit
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.secondaryFont()
        statusLabel.adjustsFontForContentSizeCategory = true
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
            dotView.widthAnchor.constraint(equalToConstant: 10),
            dotView.heightAnchor.constraint(equalToConstant: 10),
            doneButton.heightAnchor.constraint(equalToConstant: 44),
            recordingStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.md),
            recordingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.sm),
            recordingStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 22),
            statusIconView.heightAnchor.constraint(equalToConstant: 22),
            retryButton.heightAnchor.constraint(equalToConstant: 44),
            statusStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.md),
            statusStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.sm),
            statusStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 56),
        ])
        isAccessibilityElement = true
        setState(.recording)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 切状态（VoiceButton 状态机）：processing 转圈、success 对勾、
    /// error 红字＋重试；切走 recording 即停红点呼吸。
    func setState(_ state: State) {
        currentState = state
        dotView.layer.removeAllAnimations()
        dotView.alpha = 1
        switch state {
        case .recording:
            recordingStack.isHidden = false
            statusStack.isHidden = true
            elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(0)
            for height in levelBarHeights { height.constant = 4 }
            accessibilityLabel = NSLocalizedString("composer.voice.recording", comment: "")
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            UIView.animate(withDuration: 0.8, delay: 0, options: [.autoreverse, .repeat, .allowUserInteraction], animations: { // beary-lint: allow（录音红点呼吸，非转场动效）
                self.dotView.alpha = 0.25
            }, completion: nil)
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

    /// 录音中每 0.25 秒刷一次：已录时长（00:12）＋波形条高度（由真电平驱动）。
    func updateElapsed(_ seconds: TimeInterval, level: Float) {
        guard currentState == .recording else { return }
        elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(seconds)
        let clamped = max(0, min(1, level))
        for (index, height) in levelBarHeights.enumerated() {
            let phase = abs(sin(Float(index) * 1.3))
            height.constant = 4 + CGFloat(clamped * (0.4 + 0.6 * phase) * 20)
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
            self.layoutIfNeeded()
        }, completion: nil)
    }

    @objc private func didTapDone() {
        onDone?()
    }

    @objc private func didTapRetry() {
        onRetry?()
    }
}

/// 语音播放行（编辑器附件行与详情页共用，Audio Player 结构，见文件头注释；
/// Li 2026-12-08 定按干净预览做）：黑色圆形播放钮＋录音名＋进度条＋
/// 左右时长（当前在左、总时长在右，均 00:12）；播本地文件（AVAudioPlayer）。
/// 播放态（播／停、进度、时长）集中在本行内部管理，编辑器与详情页
/// 共用同一组件、不各自管态——对应 ElevenLabs Audio Player 由一个
/// provider 集中管态的做法，只是 UIKit 里没有 provider，态收在组件内。
/// 视觉按 Beary 的干净版来：黑圆钮用墨色填（浅黑／深近白）、字形用底色
/// （浅白／深近黑），两档都对比正确；行底 surface2、墨色字、系统字体。
final class BearyVoicePlayerView: UIView, AVAudioPlayerDelegate {
    // .custom：.system 钮在 iOS 26 会走系统 configuration 自绘，
    // backgroundColor/layer 圆角被盖掉，黑圆与图标一起消失（2026-12-13 真机）。
    private let playButton = UIButton(type: .custom)
    private let nameLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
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
        playButton.backgroundColor = BearyColors.ink
        playButton.layer.cornerRadius = 999 // 全圆放行值，44 钮上与半高 22 视觉全等
        playButton.clipsToBounds = true
        playButton.adjustsImageWhenHighlighted = false
        playButton.adjustsImageWhenDisabled = false
        playButton.tintColor = BearyColors.bg
        playButton.setImage(UIImage(named: "icon_play"), for: .normal)
        playButton.accessibilityLabel = NSLocalizedString("composer.voice.play", comment: "")
        playButton.addTarget(self, action: #selector(didTapPlay), for: .touchUpInside)
        playButton.bearyAddPressFeedback()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.secondaryFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.numberOfLines = 1
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progressTintColor = BearyColors.ink
        progressView.trackTintColor = BearyColors.line
        progressView.progress = 0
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
        let middleStack = UIStackView(arrangedSubviews: [nameLabel, progressView, timeStack])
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
            middleStack.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: BearySpace.md),
            middleStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.md),
            middleStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 56),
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
    /// （调用方按无录音处理，不留空行）。
    @discardableResult
    func configure(fileURL: URL, name: String) -> Bool {
        stopPlayback()
        guard let player = try? AVAudioPlayer(contentsOf: fileURL),
              player.duration.isFinite, player.duration > 0 else { return false }
        player.delegate = self
        player.prepareToPlay()
        self.player = player
        duration = player.duration
        nameLabel.text = name
        durationLabel.text = BearyVoiceStore.formattedRecordingTime(duration)
        currentLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        progressView.progress = 0
        setPlaying(false)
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
            setPlaying(false)
        }
        progressView.progress = 0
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
            setPlaying(false)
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
                setPlaying(false)
                return
            }
            setPlaying(true)
            progressTimer?.invalidate()
            progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self = self, let player = self.player, self.isPlaying else { return }
                self.currentLabel.text = BearyVoiceStore.formattedRecordingTime(player.currentTime)
                if self.duration > 0 {
                    self.progressView.setProgress(Float(player.currentTime / self.duration), animated: true)
                }
            }
        }
    }

    private func setPlaying(_ playing: Bool) {
        isPlaying = playing
        let name = playing ? "icon_pause" : "icon_play"
        playButton.setImage(UIImage(named: name), for: .normal)
        playButton.accessibilityLabel = NSLocalizedString(playing ? "composer.voice.pause" : "composer.voice.play", comment: "")
        accessibilityLabel = NSLocalizedString(playing ? "composer.voice.pause" : "composer.voice.play", comment: "")
        accessibilityValue = BearyVoiceStore.formattedRecordingTime(player?.currentTime ?? 0)
    }

    // MARK: - AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        setPlaying(false)
        progressTimer?.invalidate()
        progressTimer = nil
        player.currentTime = 0
        progressView.progress = 0
        currentLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
