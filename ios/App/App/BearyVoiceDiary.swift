import UIKit
import AVFoundation
import Darwin

// ===== 语音日记 App 端（录音＋播放，不转录）=====
// 口径（Li 2026-12-08 定）：只需要一个录音功能，不要搞复杂。
// 两个来源：① App 内直接录；② 手机其他 App 里的录音文件导进来
// （系统文件选择器，见编辑器 didTapVoice）。
// 不做转录（Li 同日改定），不引 WhisperKit、不接 SpeechAnalyzer。
// 音频落语音库 beary_voice_<uid>/：草稿期文件名 <voiceId>.<ext>，
// 发布成功后改名 <entryId>.<ext>；录音直接写语音库（不经 tmp），
// 起录先落引用 sidecar（<voiceId>.recording.json），杀 App／崩溃后
// 启动核对归属，证据不足时保留原件（见 BearyVoiceRecovery）。发布／编辑时音频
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
/// Receipt for one prepared local editor recording, not an admission
/// authority. The original document ticket remains the sole clear fence.
/// Only the existing archive writer can confirm actual primary publication.
final class BearyEditorVoiceMarkerReceipt {
    let voiceId: String
    let sourceStamp: BearyEditorPreparedFile.Stamp
    let url: URL
    let stamp: BearyEditorPreparedFile.Stamp
    let entryId: String
    let hash: String

    private let lock = NSLock()
    private var retired = false
    private var inPrimary = false
    private var writeAttempted = false
    private var verified = false
    private var verifiedMatches = false
    // Sticky after exact V publication or ambiguous post-write failure;
    // a later preflight failure cannot clear that existing obligation.
    private enum Obligation { case none, confirmed, uncertain }
    private var obligation = Obligation.none

    init(voiceId: String, sourceStamp: BearyEditorPreparedFile.Stamp,
         url: URL, stamp: BearyEditorPreparedFile.Stamp, entryId: String, hash: String) {
        self.voiceId = voiceId
        self.sourceStamp = sourceStamp
        self.url = url
        self.stamp = stamp
        self.entryId = entryId
        self.hash = hash
    }

    var isRetired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return retired
    }

    /// A prepared receipt with no actual primary effect may be retired even
    /// while its ordinary recording-recovery marker exists. In-flight or
    /// potentially published evidence must not be overwritten by a new intent.
    func retireForChangedIntent(markerAbsent: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !inPrimary, obligation == .none || markerAbsent else { return false }
        retired = true
        return true
    }

    func beginPrimaryAttempt() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !retired, !inPrimary else { return false }
        inPrimary = true
        writeAttempted = false
        verified = false
        verifiedMatches = false
        return true
    }

    func noteWriteAttempt() {
        lock.lock()
        defer { lock.unlock() }
        if inPrimary { writeAttempted = true }
    }

    func noteVerifiedRows(_ rows: [Entry]) {
        let matches = rows.filter { $0.id == entryId }
        lock.lock()
        defer { lock.unlock() }
        guard inPrimary else { return }
        verified = true
        verifiedMatches = matches.count == 1 && matches[0].voiceKey?.lowercased() == hash.lowercased()
        if verifiedMatches { obligation = .confirmed }
    }

    func finishPrimaryAttempt() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard inPrimary else { return false }
        if writeAttempted && !verified, obligation == .none { obligation = .uncertain }
        inPrimary = false
        return verified && verifiedMatches
    }
}

/// Exact same-day editor replacement. Keep the old recording bytes in the
/// existing content cache before atomic replacement. Never sweep a stem.
struct BearyEditorVoiceReplacementPlan {
    let audio: BearyEditorPreparedFile
    let oldAudio: [URL: BearyEditorPreparedFile.Stamp]
    let transcript: BearyEditorPreparedFile?
    let transcriptSource: URL?
    let transcriptSourceStamp: BearyEditorPreparedFile.Stamp?
    let oldTranscript: URL?
    let oldTranscriptStamp: BearyEditorPreparedFile.Stamp?

    static func prepare(audio: BearyEditorPreparedFile, voiceId: String, entryId: String,
                        originalVoiceKey: String?, originalVoiceDuration: Int?, accountId: Int?,
                        clearTicket: BearyLocalClearDurableState.LocalMutationTicket,
                        isCurrent: () -> Bool) -> BearyEditorVoiceReplacementPlan? {
        guard isCurrent(), audio.isUnchanged(),
              let dir = BearyVoiceStore.readOnlyDirectory(forAccount: accountId) else { return nil }
        let stem = BearyVoiceStore.sanitizedId(entryId)
        guard audio.target.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
              audio.target.deletingPathExtension().lastPathComponent == stem,
              audio.source.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
              audio.source.deletingPathExtension().lastPathComponent == voiceId,
              BearyVoiceStore.supportedExtensions.contains(audio.target.pathExtension.lowercased()),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              audio.targetStamp == .absent || names.contains(audio.target.lastPathComponent) else { return nil }
        var oldFingerprints = Set<String>()
        var oldAudio: [URL: BearyEditorPreparedFile.Stamp] = [:]
        for name in names where name.hasPrefix(stem + ".")
            && BearyVoiceStore.supportedExtensions.contains((name as NSString).pathExtension.lowercased()) {
            let url = dir.appendingPathComponent(name)
            if url == audio.source || (url == audio.target && audio.temporary == nil) { continue }
            guard isCurrent(), let stamp = BearyEditorPreparedFile.stamp(url),
                  case .present(_, _, let mode, let bytes, _, _, _, _) = stamp,
                  mode & UInt16(S_IFMT) == UInt16(S_IFREG),
                  let expected = originalVoiceKey, BearyCloudKitSync.isContentHash(expected),
                  BearyEditorPreparedFile.hashFile(url, isCurrent: isCurrent) == expected.lowercased(),
                  BearyEditorPreparedFile.stamp(url) == stamp else { return nil }
            if !BearyCloudKitSync.editorEnsurePersistentMedia(forKey: expected, clearTicket: clearTicket) {
                guard (try? BearyCloudKitSync.cacheMediaFile(at: url, totalBytes: bytes, progress: nil,
                    isCancelled: { !isCurrent() }, editorClearTicket: clearTicket,
                    expectedEditorHash: expected)) == expected else { return nil }
            }
            guard isCurrent(), BearyEditorPreparedFile.stamp(url) == stamp else { return nil }
            if let originalVoiceDuration { oldFingerprints.insert("\(bytes)-\(originalVoiceDuration)") }
            if url != audio.target { oldAudio[url] = stamp }
        }
        // Source == target: metadata drift may not delete the actual source
        // or its existing transcript. No new transcript adoption here.
        if audio.source == audio.target {
            return BearyEditorVoiceReplacementPlan(audio: audio, oldAudio: oldAudio, transcript: nil,
                transcriptSource: nil, transcriptSourceStamp: nil, oldTranscript: nil, oldTranscriptStamp: nil)
        }
        let transcriptSource = dir.appendingPathComponent("\(BearyVoiceStore.sanitizedId(voiceId)).transcript.json")
        let transcriptTarget = dir.appendingPathComponent("\(stem).transcript.json")
        guard let sourceStamp = BearyEditorPreparedFile.stamp(transcriptSource),
              let targetStamp = BearyEditorPreparedFile.stamp(transcriptTarget) else { return nil }
        func readable(_ url: URL, stamp: BearyEditorPreparedFile.Stamp) -> Bool {
            if stamp == .absent { return true }
            guard isCurrent(), case .present(_, _, let mode, _, _, _, _, _) = stamp,
                  mode & UInt16(S_IFMT) == UInt16(S_IFREG), url.isFileURL,
                  let data = try? Data(contentsOf: url), // local-first: allow local transcript sidecar file only
                  (try? JSONDecoder().decode(BearyTranscriptRecord.self, from: data)) != nil else { return false }
            return BearyEditorPreparedFile.stamp(url) == stamp
        }
        guard readable(transcriptSource, stamp: sourceStamp), readable(transcriptTarget, stamp: targetStamp) else { return nil }
        let transcript: BearyEditorPreparedFile?
        if sourceStamp != .absent {
            guard let prepared = BearyEditorPreparedFile.prepare(source: transcriptSource, target: transcriptTarget,
                    allowReplacement: true, isCurrent: isCurrent),
                  prepared.sourceStamp == sourceStamp, prepared.targetStamp == targetStamp else { return nil }
            transcript = prepared
        } else {
            transcript = nil
        }
        if targetStamp != .absent, transcript?.temporary != nil || transcript == nil {
            // On a retry, the new audio may already occupy the old extension.
            // Reconstruct only the old fingerprint from the independently
            // verified, previously preserved content-addressed old bytes.
            if oldFingerprints.isEmpty, let originalVoiceKey, let originalVoiceDuration,
               BearyCloudKitSync.editorEnsurePersistentMedia(forKey: originalVoiceKey, clearTicket: clearTicket),
               let oldURL = BearyCloudKitSync.editorLocalMediaURL(forKey: originalVoiceKey, clearTicket: clearTicket),
               let oldStamp = BearyEditorPreparedFile.stamp(oldURL),
               case .present(_, _, let mode, let bytes, _, _, _, _) = oldStamp,
               mode & UInt16(S_IFMT) == UInt16(S_IFREG),
               BearyEditorPreparedFile.hashFile(oldURL, isCurrent: isCurrent) == originalVoiceKey.lowercased(),
               BearyEditorPreparedFile.stamp(oldURL) == oldStamp {
                oldFingerprints.insert("\(bytes)-\(originalVoiceDuration)")
            }
            // The old target must actually describe the proven old audio;
            // a readable but unrelated/legacy unknown sidecar is not deletion
            // authority. A retry with the new exact transcript already there
            // is instead recognized by the prepared equality receipt.
            guard transcriptTarget.isFileURL,
                  let bytes = try? Data(contentsOf: transcriptTarget), // local-first: allow local transcript sidecar only
                  let record = try? JSONDecoder().decode(BearyTranscriptRecord.self, from: bytes),
                  let fingerprint = record.sourceFingerprint, oldFingerprints.contains(fingerprint),
                  BearyEditorPreparedFile.stamp(transcriptTarget) == targetStamp else { return nil }
        }
        return BearyEditorVoiceReplacementPlan(audio: audio, oldAudio: oldAudio, transcript: transcript,
            transcriptSource: transcriptSource, transcriptSourceStamp: sourceStamp,
            oldTranscript: transcriptTarget, oldTranscriptStamp: targetStamp)
    }

    func isUnchanged() -> Bool {
        audio.isUnchanged() && oldAudio.allSatisfy { BearyEditorPreparedFile.stamp($0.key) == $0.value }
            && transcript?.isUnchanged() != false
            && transcriptSource.map { BearyEditorPreparedFile.stamp($0) == transcriptSourceStamp } != false
            && oldTranscript.map { BearyEditorPreparedFile.stamp($0) == oldTranscriptStamp } != false
    }

    /// Called only after exact primary receipt and original clear admission.
    /// No hashing/streaming or stem-wide deletion under the short claim.
    func commit() -> Bool {
        guard isUnchanged(), audio.install() else { return false }
        if let transcript {
            guard BearyStoreSchema.mayWrite(to: transcript.target), transcript.install() else { return false }
        } else if let oldTranscript, let oldTranscriptStamp, oldTranscriptStamp != .absent {
            guard BearyEditorPreparedFile.stamp(oldTranscript) == oldTranscriptStamp,
                  BearyStoreSchema.mayWrite(to: oldTranscript) else { return false }
            do { try FileManager.default.removeItem(at: oldTranscript) }
            catch { return false }
            guard BearyEditorPreparedFile.stamp(oldTranscript) == .absent else { return false }
        }
        for (url, stamp) in oldAudio {
            guard BearyEditorPreparedFile.stamp(url) == stamp else { return false }
            do { try FileManager.default.removeItem(at: url) }
            catch { return false }
            guard BearyEditorPreparedFile.stamp(url) == .absent else { return false }
        }
        return true
    }
}

enum BearyVoiceStore {
    /// 导入支持的扩展名（AVAudioPlayer 能播的常见音频格式；
    /// 文件选择器另有 UTType.audio 一道关）。
    static let supportedExtensions = BearyVoiceFileNaming.supportedExtensions

    /// 语音库目录（不存在即建；单桶恒 beary_voice_-1，nil 账号
    /// 同归本地桶——151 反馈游客导入录音恒失败即此守卫，与草稿
    /// 保存失败同根，见 #4154 对草稿／图片目录的同款归一）。
    static func readOnlyDirectory(forAccount accountId: Int?) -> URL? {
        _ = accountId
        return BearyVoiceFileNaming.directory
    }

    static func directory(forAccount accountId: Int?) -> URL? {
        guard let dir = readOnlyDirectory(forAccount: accountId) else { return nil }
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.ensureDirectory(at: dir)
        }
        return dir
    }

    /// entryId 只留字母／数字／-／_，其余字符换成 -（与
    /// BearyDraftStore.editCheckpointFileURL 同款口径，防路径穿越）。
    static func sanitizedId(_ id: String) -> String {
        BearyVoiceFileNaming.sanitizedId(id)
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

    /// 导入音频落库：源文件拷进语音库，文件名 <voiceId>.<源扩展名>；
    /// 成功返回 (voiceId, ext)，失败返回 nil。
    static func importAudio(from sourceURL: URL, accountId: Int?, origin: BearyRecordingRecovery.Origin,
                            clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) -> (voiceId: String, fileExtension: String)? {
        BearyRecordingRecovery.Marker.importAudio(from: sourceURL, accountId: accountId, origin: origin,
                                                    clearTicket: clearTicket) { directory(forAccount: accountId) }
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
            try FileManager.moveItemReplacing(at: sourceURL, to: destURL)
            clearRecordingReference(voiceId: voiceId, accountId: accountId)
            return true
        } catch {
            return false
        }
    }

    static func copyForCommit(voiceId: String, fileExtension: String, toEntryId entryId: String, accountId: Int?) -> Bool {
        guard let source = fileURL(forVoiceId: voiceId, fileExtension: fileExtension, accountId: accountId),
              let target = fileURL(forVoiceId: sanitizedId(entryId), fileExtension: fileExtension, accountId: accountId),
              FileManager.default.fileExists(atPath: source.path) else { return false }
        return BearyRecordingRecovery.Marker.copyForCommit(source: source, target: target) {
            BearyDiaryAttachmentStore.fileHash(at: $0)
        }
    }

    static func permitsPublicationRetry(voice: BearyDraftVoiceItem?, entryId: String, accountId: Int?) -> Bool {
        guard let dir = directory(forAccount: accountId),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return false }
        let stem = sanitizedId(entryId)
        let targets = names.filter {
            $0.hasPrefix(stem + ".") && supportedExtensions.contains(($0 as NSString).pathExtension.lowercased())
        }
        guard let voice else { return targets.isEmpty }
        guard BearyTranscriptStore.permitsPublicationRetry(voiceId: voice.voiceId, toEntryId: entryId, accountId: accountId) else { return false }
        if targets.isEmpty { return true }
        guard targets.count == 1, targets[0] == stem + "." + voice.fileExtension,
              let source = fileURL(forVoiceId: voice.voiceId, fileExtension: voice.fileExtension, accountId: accountId),
              let hash = BearyDiaryAttachmentStore.fileHash(at: source) else { return false }
        return BearyDiaryAttachmentStore.fileHash(at: dir.appendingPathComponent(targets[0])) == hash
    }

    static func deleteCommittedDraftSourceIfUnreferenced(_ voice: BearyDraftVoiceItem, entryId: String, accountId: Int) {
        let sourceId = voice.voiceId
        guard UUID(uuidString: sourceId) != nil, sourceId != sanitizedId(entryId),
              let drafts = BearyDraftStore.completeExportDrafts(forAccount: accountId),
              !drafts.contains(where: { $0.voice?.voiceId == sourceId }),
              let entries = BearyEntrySyncStore.strictReceiptEntries(accountId: accountId, matching: [sourceId, sourceId.lowercased(), sourceId.uppercased()]),
              entries.isEmpty,
              let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId),
              !trash.contains(where: { sanitizedId($0.id) == sourceId }),
              permitsPublicationRetry(voice: voice, entryId: entryId, accountId: accountId),
              audioURL(forEntryId: entryId, accountId: accountId) != nil else { return }
        deleteVoiceId(sourceId, accountId: accountId)
        BearyTranscriptStore.delete(forKey: sourceId, accountId: accountId)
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

    /// Playback-row metadata only. No AVAudioPlayer or audio-session
    /// preparation while a card is merely being configured. Existing import
    /// and recovery validation still uses duration(of:) unchanged.
    private final class PlaybackMetadataBox {
        let identity: BearyDraftImageStore.VideoFileFingerprint
        let duration: TimeInterval
        init(identity: BearyDraftImageStore.VideoFileFingerprint, duration: TimeInterval) {
            self.identity = identity
            self.duration = duration
        }
    }

    private static let playbackMetadataCache: NSCache<NSString, PlaybackMetadataBox> = {
        let cache = NSCache<NSString, PlaybackMetadataBox>()
        cache.countLimit = 128
        return cache
    }()

    private static let playbackMetadataQueue = DispatchQueue(label: "beary.voice.playback.metadata", qos: .utility)
    static func requestPlaybackMetadata(of url: URL,
        completion: @escaping ((identity: BearyDraftImageStore.VideoFileFingerprint, duration: TimeInterval)?) -> Void) {
        playbackMetadataQueue.async { completion(playbackMetadata(of: url)) }
    }

    static func cachedPlaybackDuration(of url: URL, identity: BearyDraftImageStore.VideoFileFingerprint) -> TimeInterval? {
        let key = url.standardizedFileURL.path as NSString
        guard let cached = playbackMetadataCache.object(forKey: key), cached.identity == identity else { return nil }
        return cached.duration
    }

    /// Called on a background queue. AVAudioFile and AVURLAsset metadata
    /// are hints, not equivalent to AVAudioPlayer's actual ability to play.
    static func playbackMetadata(of url: URL) -> (identity: BearyDraftImageStore.VideoFileFingerprint, duration: TimeInterval)? {
        guard url.isFileURL, supportedExtensions.contains(url.pathExtension.lowercased()),
              let before = BearyDraftImageStore.VideoFileFingerprint.read(url) else { return nil }
        let key = url.standardizedFileURL.path as NSString
        if let cached = playbackMetadataCache.object(forKey: key), cached.identity == before {
            return (before, cached.duration)
        }
        func usable(_ value: TimeInterval) -> Bool {
            value.isFinite && value > 0 && value < Double(Int.max / 10)
        }
        let seconds: TimeInterval
        if let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0,
           usable(Double(file.length) / file.processingFormat.sampleRate) {
            seconds = Double(file.length) / file.processingFormat.sampleRate
        } else {
            // Some imported containers are readable by AVFoundation's asset
            // metadata even when AVAudioFile cannot open the packet format.
            // Do not create a player as an eager fallback.
            let asset = AVURLAsset(url: url)
            let duration = CMTimeGetSeconds(asset.duration)
            guard !asset.tracks(withMediaType: .audio).isEmpty, usable(duration) else { return nil }
            seconds = duration
        }
        guard BearyDraftImageStore.VideoFileFingerprint.read(url) == before else { return nil }
        playbackMetadataCache.setObject(PlaybackMetadataBox(identity: before, duration: seconds), forKey: key)
        return (before, seconds)
    }

    /// 引用 sidecar 文件名后缀：起录／导入落库时先写，草稿引用
    /// 或检查点落盘后由启动恢复核对，完整确认归属后才移除标记。
    static let recordingReferenceSuffix = BearyRecordingRecovery.suffix

    static func recordingReferenceURL(voiceId: String, accountId: Int?) -> URL? {
        guard let dir = directory(forAccount: accountId) else { return nil }
        return dir.appendingPathComponent(voiceId + recordingReferenceSuffix)
    }

    static func clearRecordingReference(voiceId: String, accountId: Int?) {
        guard let url = recordingReferenceURL(voiceId: voiceId, accountId: accountId) else { return }
        _ = BearyRecordingRecovery.Marker.withdraw(voiceId, in: url.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: url)
    }

    /// 起录落点：新 voiceId、语音库内 <voiceId>.m4a、先落引用
    /// sidecar 再回 URL——录音从第一帧起就在语音库，进程被杀
    /// 也有文件＋引用可恢复，不再经 tmp 中转。
    static func beginRecordingFile(accountId: Int?, origin: BearyRecordingRecovery.Origin) -> (voiceId: String, url: URL)? {
        guard let directory = directory(forAccount: accountId) else { return nil }
        return BearyRecordingRecovery.Marker.reserve(in: directory, accountId: accountId, origin: origin, ext: "m4a")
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
        // A hash-backed playback (including restored backups) must not
        // remove a recording that appeared after the initial stem lookup.
        // Copy to a unique temporary sibling, verify, then link without
        // clobbering an existing target. Do not touch a competing file.
        let staged = dir.appendingPathComponent(".voice-materialize-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
            try FileManager.default.copyItem(at: cached, to: staged)
            guard BearyDiaryAttachmentStore.fileHash(at: staged) == voiceKey else { return nil }
            if let competing = audioURL(forEntryId: entryId, accountId: accountId) {
                return competing.pathExtension.lowercased() == ext
                    && BearyDiaryAttachmentStore.fileHash(at: competing) == voiceKey ? competing : nil
            }
            try FileManager.default.linkItem(at: staged, to: dest)
            return dest
        } catch {
            // Atomic link refuses an existing path; only a matching winner
            // is equivalent to our staged bytes. A newer recording is never
            // overwritten or deleted by this lazy materialization.
            guard let competing = audioURL(forEntryId: entryId, accountId: accountId),
                  competing.pathExtension.lowercased() == ext,
                  BearyDiaryAttachmentStore.fileHash(at: competing) == voiceKey else { return nil }
            return competing
        }
    }

    static func displayedSecond(_ seconds: TimeInterval) -> Int {
        max(0, Int(seconds.rounded()))
    }

    /// 时长文案：mm:ss（00:12；录音计时与播放行左右时长同款，
    /// 与视频的 m:ss 不是同一口径，见干净预览）。
    static func formattedRecordingTime(_ seconds: TimeInterval) -> String {
        let total = displayedSecond(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// 录音器：AVAudioRecorder，AAC m4a，44.1kHz 单声道 64kbps
/// （一分钟约 0.5MB；上限 30 分钟，到点自动停录、已录部分
/// 照常成稿，调用方凭 reachedMaxDuration 提示）。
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
    /// 单段录音上限（秒）：30 分钟。
    static let maxDuration: TimeInterval = 30 * 60
    /// 本次是否因到上限自动停录（onFinish 前置位，调用方读它提示）。
    private(set) var reachedMaxDuration = false
    /// 录音中每帧回一次（60fps 平滑电平）（已录时长，麦克风电平 0...1，主线程；
    /// 调用方刷弹窗计时与曲线振幅）。
    var onElapsed: ((TimeInterval, Float) -> Void)?
    /// 停表回调（主线程）：成功即 (voiceId, duration 秒数)，失败即原因。
    var onFinish: ((Result<(voiceId: String, duration: Int), Failure>) -> Void)?

    private var recorder: AVAudioRecorder?
    private var startDate: Date?
    private var accountId: Int?
    /// 本次录音的 voiceId（起录时在语音库定下，停表直接回它）。
    var recoveryOrigin: BearyRecordingRecovery.Origin?
    private var recordingVoiceId: String?

    // Ephemeral capability. Only the live recorder can seal its reserved output.
    fileprivate struct DraftAuthority {
        fileprivate let capture: BearyRecordingRecovery.Capture
        let owner: Int
        fileprivate let auth: Int
        fileprivate let session: Int
        fileprivate let clear: Int
        fileprivate let purge: Int
        fileprivate let bucketPurge: Int
        fileprivate let revision: UUID
        fileprivate let acceptsEditor: (Bool) -> Bool

        fileprivate func workerCurrent() -> Bool {
            let manager = SessionManager.shared
            return manager.currentUser?.id == owner && manager.identityResolved
                && !manager.authUnknown && !manager.cloudSessionExpired
                && manager.mcpSessionRevision == revision
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == capture.document.ownerGeneration
                && manager.currentAuthEpoch == auth && manager.currentSessionGeneration == session
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
                && BearyEntrySync.shared.purgeGeneration(forAccountId: owner) == purge
                && BearyEntrySync.shared.purgeGeneration(forAccountId: SessionManager.localAccountId) == bucketPurge
                && BearyLocalClearDurableState.acceptsLocalMutation(capture.document.ticket)
        }

        fileprivate func editorCurrent(requireForeground: Bool = true) -> Bool {
            Thread.isMainThread && workerCurrent() && acceptsEditor(requireForeground)
                && BearyDraftStore.currentAccountId == SessionManager.localAccountId
        }
    }

    struct DraftPlayback {
        fileprivate let authority: DraftAuthority
        fileprivate let url: URL
        fileprivate let identity: BearyDraftImageStore.VideoFileFingerprint
        var owner: Int { authority.owner }

        fileprivate func current(requireForeground: Bool = true) -> Bool {
            authority.editorCurrent(requireForeground: requireForeground) && !BearySettingsViewController.hasUnresolvedLocalClear
                && BearyVoiceFileNaming.directory?.appendingPathComponent(url.lastPathComponent) == url
                && BearyDraftImageStore.VideoFileFingerprint.read(url) == identity
        }
    }

    private var draftAuthority: DraftAuthority?
    private(set) var requiresDraftPlayback = false
    private var startedFile: (url: URL, device: dev_t, inode: ino_t, birth: timespec)?
    private(set) var draftPlayback: DraftPlayback?

    func bindNewDraft(_ capture: BearyRecordingRecovery.Capture, acceptsEditor: @escaping (Bool) -> Bool) {
        let origin = capture.origin
        let manager = SessionManager.shared
        guard Thread.isMainThread, recordingGeneration == 0, !requiresDraftPlayback,
              origin == recoveryOrigin, origin.kind == .newDraft, origin.action == .microphone,
              origin.unresolved == nil, origin.documentId == nil, !origin.deviceOnly,
              let owner = origin.localOwner, owner > 0, owner == origin.accountId,
              owner == capture.document.session.accountId, capture.document.ticket == localClearTicket,
              BearyVoiceRecovery.localOwner()?.id == owner, acceptsEditor(true),
              BearyDraftStore.currentAccountId == SessionManager.localAccountId,
              !BearySettingsViewController.hasUnresolvedLocalClear else { return }
        requiresDraftPlayback = true
        draftAuthority = DraftAuthority(capture: capture, owner: owner, auth: manager.currentAuthEpoch,
            session: manager.currentSessionGeneration, clear: BearyCloudKitCheckpointStore.currentClearEpoch,
            purge: BearyEntrySync.shared.purgeGeneration(forAccountId: owner),
            bucketPurge: BearyEntrySync.shared.purgeGeneration(forAccountId: SessionManager.localAccountId),
            revision: manager.mcpSessionRevision, acceptsEditor: acceptsEditor)
    }

    private var displayLink: CADisplayLink?
    private var smoothedLevel: Float = 0
    private var lastTick: CFTimeInterval = 0
    private var interruptionObserver: NSObjectProtocol?
    private var clearObserver: NSObjectProtocol?
    // Constructed for one explicit start action, before permission can
    // suspend that action. Never acquire a fresh ticket on a late callback.
    private let localClearTicket: BearyLocalClearDurableState.LocalMutationTicket?
    var acceptsCapture: (() -> Bool)?

    init(clearTicket: BearyLocalClearDurableState.LocalMutationTicket? = BearyLocalClearDurableState.captureLocalMutation()) {
        localClearTicket = clearTicket
        super.init()
    }

    private var recordingGeneration: UInt64 = 0
    private var finished = false

    deinit {
        displayLink?.invalidate()
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = clearObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        // 析构即停录（编辑器中途退出时麦克风不一直开着）；不调 onFinish。
        // 文件已在语音库＋引用 sidecar 在，启动清扫会恢复成草稿，
        // 不在这里删（与杀 App 同款恢复路径）。
        // 没起录就析构不碰会话（免得停掉别处正在播的音频）。
        if recorder != nil {
            recorder?.stop()
            BearySoundPlayer.restoreAmbientSession()
        }
    }

    /// 开始录音：先要麦克风权限（被拒即 permissionDenied），再配会话起录。
    /// 回调在主线程。
    func start(accountId: Int?) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.start(accountId: accountId) }
            return
        }
        guard !isRecording else { return }
        stopObservingClear()
        recordingGeneration &+= 1
        let generation = recordingGeneration
        if generation != 1 { draftAuthority = nil }
        startedFile = nil
        draftPlayback = nil
        self.accountId = accountId
        finished = false
        reachedMaxDuration = false
        guard BearyLocalClearDurableState.acceptsLocalMutation(localClearTicket) else {
            queueFinish(.failure(.saveFailed), generation: generation)
            return
        }
        // The explicit clear posts this event synchronously on main after
        // retiring admission and before starting its sweep worker.
        clearObserver = NotificationCenter.default.addObserver(
            forName: BearyLocalClearDurableState.didBeginNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            self?.retireForClear()
        }
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .denied:
            queueFinish(.failure(.permissionDenied), generation: generation)
            return
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    guard self.recordingGeneration == generation, !self.finished else { return }
                    guard BearyLocalClearDurableState.acceptsLocalMutation(self.localClearTicket) else {
                        self.retireForClear()
                        return
                    }
                    if granted {
                        self.beginRecording(generation: generation)
                    } else {
                        self.queueFinish(.failure(.permissionDenied), generation: generation)
                    }
                }
            }
            return
        case .granted:
            beginRecording(generation: generation)
        @unknown default:
            beginRecording(generation: generation)
        }
    }

    private func beginRecording(generation: UInt64) {
        guard recordingGeneration == generation, !finished else { return }
        guard acceptsCapture?() != false else {
            queueFinish(.failure(.saveFailed), generation: generation)
            return
        }
        // Only startup's finite sidecar / file creation is admitted. The
        // live recording never holds a claim across frames: clear stops it
        // synchronously before the worker and invalidates its receipt.
        let admitted = BearyLocalClearDurableState.withLocalMutation(localClearTicket) {
            beginRecordingAdmitted(generation: generation)
            return true
        }
        if admitted != true { retireForClear() }
    }

    private func beginRecordingAdmitted(generation: UInt64) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            queueFinish(.failure(.sessionFailed), generation: generation)
            return
        }
        // 直接写语音库：先落引用 sidecar 再起录，杀 App 也能恢复。
        guard let recoveryOrigin,
              let (voiceId, recordURL) = BearyVoiceStore.beginRecordingFile(accountId: accountId, origin: recoveryOrigin) else {
            BearySoundPlayer.restoreAmbientSession()
            queueFinish(.failure(.saveFailed), generation: generation)
            return
        }
        recordingVoiceId = voiceId
        var prior = stat()
        if let authority = draftAuthority {
            // Permission may have suspended the action. Never renew it on return.
            if !authority.editorCurrent() || authority.capture.origin != recoveryOrigin
                || authority.owner != accountId || recordURL.path.withCString({ Darwin.lstat($0, &prior) }) == 0
                || errno != ENOENT {
                draftAuthority = nil
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        guard let recorder = try? AVAudioRecorder(url: recordURL, settings: settings) else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            BearySoundPlayer.restoreAmbientSession()
            queueFinish(.failure(.startFailed), generation: generation)
            return
        }
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            BearySoundPlayer.restoreAmbientSession()
            queueFinish(.failure(.startFailed), generation: generation)
            return
        }
        // A failed local proof only disables automatic restart recovery.
        // Never fail a live recording or remove its bytes for that reason.
        if draftAuthority != nil {
            var file = stat()
            if recordURL.path.withCString({ Darwin.lstat($0, &file) }) == 0,
               file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), file.st_nlink == 1 {
                startedFile = (recordURL, file.st_dev, file.st_ino, file.st_birthtimespec)
            }
        }
        BearyRecordingRecovery.Marker.bindUnpublishedAudio(recordURL)
        self.recorder = recorder
        startDate = Date()
        isRecording = true
        // 60fps 电平：噪声门限 -45dB 以下归零（安静底噪不算声音），
        // 门限...-6dB 映射 pow 1.4，门限后单层非对称 EMA
        // （攻击 τ40ms、释放 τ180ms），不再 0.25 秒一跳。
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
        guard BearyLocalClearDurableState.acceptsLocalMutation(localClearTicket), acceptsCapture?() != false else {
            retireForClear()
            return
        }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        let normalized = max(0, min(1, Float((power + 45) / 39)))
        let target = pow(normalized, 1.4)
        let dt = lastTick == 0 ? Float(1.0 / 60.0) : Float(min(0.05, link.timestamp - lastTick))
        lastTick = link.timestamp
        let tau: Float = target > smoothedLevel ? 0.04 : 0.18
        let alpha = 1 - exp(-dt / tau)
        smoothedLevel += (target - smoothedLevel) * alpha
        // 近零吸附：停顿后尾巴衰到近零直接归零，线真拉平不游走。
        if target == 0, smoothedLevel < 0.01 { smoothedLevel = 0 }
        let elapsed = Date().timeIntervalSince(start)
        onElapsed?(elapsed, smoothedLevel)
        if elapsed >= Self.maxDuration {
            reachedMaxDuration = true
            stop()
        }
    }

    /// 停表：<1 秒即丢弃（tooShort），否则拷进语音库回 voiceId 与时长。
    /// 重复调只认第一次（打断与点停止撞上时不重复回调）。
    func stop() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.stop() }
            return
        }
        guard isRecording, !finished else { return }
        guard acceptsCapture?() != false else {
            retireForClear()
            return
        }
        let generation = recordingGeneration
        let admitted = BearyLocalClearDurableState.withLocalMutation(localClearTicket) {
            stopAdmitted(generation: generation)
            return true
        }
        if admitted != true { retireForClear() }
    }

    private func stopAdmitted(generation: UInt64) {
        finished = true
        displayLink?.invalidate()
        displayLink = nil
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        guard let recorder = recorder else {
            finishFailed(.startFailed, generation: generation)
            return
        }
        let elapsed = recorder.currentTime
        let recordURL = recorder.url
        recorder.stop()
        self.recorder = nil
        isRecording = false
        BearySoundPlayer.restoreAmbientSession()
        guard let voiceId = recordingVoiceId else {
            queueFinish(.failure(.saveFailed), generation: generation)
            return
        }
        guard elapsed >= 1 else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            queueFinish(.failure(.tooShort), generation: generation)
            return
        }
        // 文件已在语音库；验可读时长才算成稿，引用 sidecar 留着
        // 等草稿引用落盘后由启动清扫删（中途被杀凭它恢复）。
        guard FileManager.default.fileExists(atPath: recordURL.path),
              BearyVoiceStore.duration(of: recordURL) != nil else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            queueFinish(.failure(.saveFailed), generation: generation)
            return
        }
        var finalFile = stat()
        if let draftAuthority, let startedFile, startedFile.url == recordURL,
           recordURL.path.withCString({ Darwin.lstat($0, &finalFile) }) == 0,
           finalFile.st_nlink == 1, finalFile.st_birthtimespec.tv_sec == startedFile.birth.tv_sec,
           finalFile.st_birthtimespec.tv_nsec == startedFile.birth.tv_nsec,
           UUID(uuidString: voiceId)?.uuidString == voiceId,
           recordURL.lastPathComponent == voiceId + ".m4a",
           let file = BearyDraftImageStore.VideoFileFingerprint.read(recordURL),
           file.device == Int64(startedFile.device), file.inode == UInt64(startedFile.inode) {
            let proof = DraftPlayback(authority: draftAuthority, url: recordURL, identity: file)
            if proof.current(requireForeground: false) { draftPlayback = proof }
        }
        let duration = Int(elapsed.rounded())
        queueFinish(.success((voiceId: voiceId, duration: duration)), generation: generation)
    }

    /// 取消录音：停表并删文件，不调 onFinish（调用方直接撤行）。
    func cancel() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.cancel() }
            return
        }
        // Cancel retires the permission and already queued terminal result.
        recordingGeneration &+= 1
        finished = true
        stopObservingClear()
        stopRecorderObservers()
        let activeRecorder = recorder
        let voiceId = recordingVoiceId
        recorder = nil
        recordingVoiceId = nil
        isRecording = false
        guard let activeRecorder else { return }
        // Replacement calls cancel after retiring the old document. Only a
        // cancellation from the original live scope may discard its audio.
        let canDiscard = acceptsCapture?() != false
        let admitted = BearyLocalClearDurableState.withLocalMutation(localClearTicket) {
            activeRecorder.stop()
            // Preserve ordinary explicit cancellation's original cleanup,
            // but never delete a file from a retired local-clear generation.
            if canDiscard, let voiceId {
                BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            }
            return true
        }
        if admitted != true { activeRecorder.stop() }
        BearySoundPlayer.restoreAmbientSession()
    }

    private func stopObservingClear() {
        if let observer = clearObserver {
            NotificationCenter.default.removeObserver(observer)
            clearObserver = nil
        }
    }

    private func stopRecorderObservers() {
        displayLink?.invalidate()
        displayLink = nil
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
    }

    private func retireForClear() {
        // Invalidate permission and terminal callbacks before stopping the
        // recorder. A native stop may enqueue callbacks. Leave the actual
        // archived recording/sidecar to the one confirmed clear worker.
        recordingGeneration &+= 1
        let generation = recordingGeneration
        finished = true
        stopObservingClear()
        stopRecorderObservers()
        let activeRecorder = recorder
        recorder = nil
        recordingVoiceId = nil
        isRecording = false
        if let activeRecorder {
            activeRecorder.stop()
            BearySoundPlayer.restoreAmbientSession()
        }
        queueFinish(.failure(.saveFailed), generation: generation)
    }

    private func queueFinish(_ result: Result<(voiceId: String, duration: Int), Failure>, generation: UInt64) {
        guard recordingGeneration == generation else { return }
        finished = true
        DispatchQueue.main.async {
            guard self.recordingGeneration == generation else { return }
            self.stopObservingClear()
            let admitted = BearyLocalClearDurableState.acceptsLocalMutation(self.localClearTicket)
            // The recording may have stopped and been verified just before
            // clear began. That is not a valid success after clear starts.
            self.onFinish?(admitted ? result : .failure(.saveFailed))
        }
    }

    private func finishFailed(_ failure: Failure, generation: UInt64) {
        isRecording = false
        BearySoundPlayer.restoreAmbientSession()
        queueFinish(.failure(failure), generation: generation)
    }
}

/// 一条线（Li 2026-12-18 定版）：未录时是静止的手绘橙线，点开始
/// 后同一条线直接波动、振幅跟实时音量走，大声峰高、停顿拉平；
/// 录完收平落进播放卡还是这条线。始终同一视图同一条路径，只改
/// 振幅与相位参数，不换视图、不淡出换图、无竖柱。
/// 曲线：161 采样点，三正弦叠加＋固定手绘抖动，两端收束锚住；
/// 录音振幅由录音器单层 EMA 平滑后直达（静音归零、线拉平），
/// 单描边无辉光。播放态振幅走时长种子确定性包络（本地文件
/// 不做波形分析，包络只作进度载体），已播段橙、未播段灰。
final class BearyVoiceCurveView: UIView {
    enum Mode {
        case idle
        case recording
    }

    private(set) var mode: Mode = .idle
    /// 当前显示振幅 0...1（向目标快起慢落插值）。
    private var amplitude: CGFloat = 0
    private var targetAmplitude: CGFloat = 0
    private var phase: CGFloat = 0
    private var lastTick: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var frozen = false
    private var lastRenderedPoints: [CGPoint] = []
    /// 手绘抖动：固定种子逐点偏移，音量越大略放大，线不机械。
    private let jitter: [CGFloat] = {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        return (0...160).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(Float((seed >> 33) % 1000) / 1000 - 0.5)
        }
    }()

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

    deinit {
        displayLink?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopLink()
        } else {
            startLink()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    /// 未录态：线静止极轻呼吸（减动效完全静止）。
    func setIdle() {
        frozen = false
        lastRenderedPoints = []
        mode = .idle
        targetAmplitude = 0
        startLink()
        setNeedsDisplay()
    }

    /// 录音态：同一条线开始波动，振幅由 pushLevel 喂。
    func setRecording() {
        frozen = false
        lastRenderedPoints = []
        mode = .recording
        amplitude = 0
        targetAmplitude = 0
        startLink()
        setNeedsDisplay()
    }

    /// 实时电平 0...1（录音器每帧喂，已门限＋平滑）：只改目标
    /// 振幅，displayLink 里直达显示，不再叠第二层平滑。
    func pushLevel(_ level: Float) {
        guard mode == .recording, !frozen else { return }
        targetAmplitude = CGFloat(max(0, min(1, level)))
    }

    /// Freeze the actual last rendered normalized points, not a new idle curve.
    func freezeForRecordedMorph() -> [CGPoint] {
        if lastRenderedPoints.isEmpty { lastRenderedPoints = curvePoints() }
        frozen = true
        stopLink()
        setNeedsDisplay()
        return lastRenderedPoints
    }

    func discardFrozenCurve() {
        frozen = true
        lastRenderedPoints = []
        stopLink()
        setNeedsDisplay()
    }

    private func startLink() {
        guard !frozen, displayLink == nil, window != nil else { return }
        let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTick = 0
    }

    private func stopLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private final class WeakTarget {
        weak var owner: BearyVoiceCurveView?
        init(_ owner: BearyVoiceCurveView) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.tick(link) }
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let dt = lastTick == 0 ? 1.0 / 60.0 : min(0.05, link.timestamp - lastTick)
        lastTick = link.timestamp
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if mode == .idle {
            // 呼吸：振幅在近乎直线与小波浪之间慢摆；减动效静止。
            targetAmplitude = reduceMotion ? 0.04 : 0.05 + 0.035 * (0.5 + 0.5 * sin(CGFloat(link.timestamp) * 1.4))
        }
        if mode == .recording {
            // 电平已在录音器门限＋单层 EMA 平滑，直达显示；
            // 静音目标为零，释放衰减后近零吸附拉平、不拖尾游走。
            amplitude = targetAmplitude
        } else {
            // 未录呼吸的振幅过渡仍快起慢落，不跳变。
            let tau: CGFloat = targetAmplitude > amplitude ? 0.03 : 0.16
            let alpha = 1 - exp(-CGFloat(dt) / tau)
            amplitude += (targetAmplitude - amplitude) * alpha
        }
        switch mode {
        case .idle:
            phase += reduceMotion ? 0 : CGFloat(dt) * 0.6
        case .recording:
            // 相位随电平：有声才流动，静音冻结；减动效相位不动、
            // 只剩振幅跟音量（指示功能保留，装饰流动停掉）。
            phase += reduceMotion ? 0 : CGFloat(dt) * 7 * amplitude
        }
        setNeedsDisplay()
    }

    private func curvePoints() -> [CGPoint] {
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        let midY = bounds.height / 2
        let maxAmp = max(2, bounds.height / 2 - 3)
        let count = jitter.count - 1
        return (0...count).map { i in
            let t = CGFloat(i) / CGFloat(count)
            let taper = pow(sin(.pi * t), 0.7)
            let wave = sin(t * 12.6 + phase) * 0.55
                + sin(t * 25.1 - phase * 1.35) * 0.3
                + sin(t * 44.0 + phase * 2.1) * 0.15
            let y = midY + (wave * amplitude * maxAmp + jitter[i] * amplitude * 1.6) * taper
            return CGPoint(x: t, y: y / bounds.height)
        }
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let points = frozen ? lastRenderedPoints : curvePoints()
        guard let first = points.first else { return }
        lastRenderedPoints = points
        let path = UIBezierPath()
        path.move(to: CGPoint(x: first.x * bounds.width, y: first.y * bounds.height))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: point.x * bounds.width, y: point.y * bounds.height))
        }
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = 2.5
        BearyColors.orange.setStroke()
        path.stroke()
    }
}

/// 动态图标圆徽（录音麦克风／播放暂停共用）：圆走 CAShapeLayer
/// 自绘（精确半径、layout 时更新 path、trait 变化重解析动态色），
/// 图标是居中 UIImageView；不依赖 backgroundColor＋999 圆角渲染
/// （真机 143 黑圆钮不渲染，自绘绕开该渲染路径）。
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

/// 录音弹窗（Li 2026-12-18 定版曲线版）：录音全程收进弹窗三态——
/// 未录（一条手绘橙线极轻呼吸＋「说一句吧」＋开始录音钮）→
/// 录音中（同一条线直接波动、振幅跟实时音量；橙点呼吸「正在听」
/// ＋计时；取消／完成圆钮）→ 录好了（波动收平，播放卡＋
/// 「转成文字」胶囊）。失败／太短进 error 态（线拉平＋原因＋重试）。
/// 无熊、无竖柱、无暂停；一段、不足 1 秒丢弃、转写录完点按，
/// 功能口径不变，录音／保存／转写逻辑在编辑器侧，本类只管呈现。
/// 录好了的播放卡就是将要进编辑器的同一个 BearyVoicePlayerView，
/// 关闭时由编辑器把它飞进录音行（共享元素，不换视图）。
final class BearyVoiceRecordSheetViewController: UIViewController, BearySystemSheetSizing {
    enum State {
        case idle
        case recording
        case processing
        case recorded
        case error
    }

    private(set) var state: State = .idle
    /// 点开始录音（编辑器起录音器）。
    var onStart: (() -> Void)?
    /// 点完成（编辑器停表）。
    var onStop: (() -> Void)?
    /// 录音中点取消／下滑关闭（编辑器取消录音器，不建项）。
    var onCancelRecording: (() -> Void)?
    /// error 态点重试（编辑器重开录音）。
    var onRetry: (() -> Void)?
    /// 点「转成文字」胶囊：编辑器先飞卡进编辑器，再起转写。
    var onTranscribe: (() -> Void)?
    /// 弹窗将被关闭（下滑／遮罩／程序关闭都走）：编辑器在此接管
    /// 录好了的播放卡飞进录音行；未录／error 关闭无事发生。
    var onWillDismiss: (() -> Void)?

    /// 同一条线贯穿三态（铁律：不换视图）。
    let curveView = BearyVoiceCurveView()
    private let titleLabel = UILabel()
    private let statusRow = UIStackView()
    private let listeningDot = UIView()
    private let listeningLabel = UILabel()
    private let elapsedLabel = UILabel()
    private let startButton = BearyHit44Button(type: .custom)
    private let cancelButton = BearyHit44Button(type: .custom)
    private let doneButton = BearyHit44Button(type: .custom)
    private let recordingButtonsRow = UIStackView()
    private let recordedStack = UIStackView()
    private let transcribeButton = BearyHit44Button(type: .custom)
    private let errorLabel = UILabel()
    private let retryButton = BearyHit44Button(type: .custom)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let contentStack = UIStackView()
    /// 录好了的播放卡容器（播放卡本体由编辑器塞进来、飞走时带走）。
    private let playerCardContainer = UIView()
    private var curveHeightConstraint: NSLayoutConstraint?
    /// 量高缓存：viewDidLayoutSubviews 每轮都调量高，进场动画／
    /// 录音中每帧计时都会触发布局，无缓存即每轮整树 fitting。
    private let heightCache = BearySystemSheet.HeightCache()
    private struct FrozenRecording {
        let points: [CGPoint]
        let frame: CGRect
        let owner: Int?
        let auth: Int
        let session: Int
        let clear: Int

        func isCurrent() -> Bool {
            owner == BearyDraftStore.currentAccountId
                && auth == SessionManager.shared.currentAuthEpoch
                && session == SessionManager.shared.currentSessionGeneration
                && clear == BearyCloudKitCheckpointStore.currentClearEpoch
                && !BearySettingsViewController.hasUnresolvedLocalClear
        }
    }
    private var frozenRecording: FrozenRecording?
    private var voiceMorph: BearyVoiceMorphOverlay?
    private weak var morphPlayer: BearyVoicePlayerView?
    private var morphTimeout: DispatchWorkItem?
    private var morphDestination: CGRect?
    /// 本段已录时长（updateElapsed 每帧记）：超 10 秒取消先弹确认。
    private var recordingElapsed: TimeInterval = 0
    /// error 态钮是否跳系统设置（麦克风被拒）：重试永远过不了，
    /// 钮改「去系统设置」；回前台已授权则切回未录态。
    private var errorOpensSettings = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.sheetBackground
        // 录音中途开减动效：脉冲停、红点常亮（UI133 N14）。
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChangedForDotPulse), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        for notice in [UIApplication.willResignActiveNotification, .bearyUserDidChange,
                       .bearyLocalDataDidClear, BearyAPI.authEpochDidChange,
                       BearyLocalClearDurableState.didBeginNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(cancelVoiceMorphForSafety), name: notice, object: nil)
        }

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.secondaryFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        titleLabel.textAlignment = .left
        titleLabel.numberOfLines = 0
        titleLabel.text = NSLocalizedString("composer.voice.say_something", comment: "")

        listeningDot.translatesAutoresizingMaskIntoConstraints = false
        listeningDot.backgroundColor = BearyColors.orange
        listeningLabel.translatesAutoresizingMaskIntoConstraints = false
        listeningLabel.font = BearyDynamicType.captionFont()
        listeningLabel.adjustsFontForContentSizeCategory = true
        listeningLabel.textColor = BearyColors.gray
        listeningLabel.text = NSLocalizedString("composer.voice.listening", comment: "")
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusRow.spacing = BearySpace.tightGap
        statusRow.addArrangedSubview(listeningDot)
        statusRow.addArrangedSubview(listeningLabel)

        elapsedLabel.translatesAutoresizingMaskIntoConstraints = false
        elapsedLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 28, weight: .semibold)
        elapsedLabel.adjustsFontForContentSizeCategory = true
        elapsedLabel.textColor = BearyColors.ink
        elapsedLabel.textAlignment = .center
        elapsedLabel.accessibilityTraits = [.staticText, .updatesFrequently]
        elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(0)

        curveHeightConstraint = curveView.heightAnchor.constraint(equalToConstant: 72)
        curveHeightConstraint?.isActive = true

        startButton.translatesAutoresizingMaskIntoConstraints = false
        startButton.setTitle(NSLocalizedString("composer.voice.start_recording", comment: ""), for: .normal)
        startButton.setTitleColor(BearyColors.onBrand, for: .normal)
        startButton.titleLabel?.font = BearyDynamicType.buttonFont()
        startButton.titleLabel?.adjustsFontForContentSizeCategory = true
        startButton.titleLabel?.numberOfLines = 0
        startButton.titleLabel?.textAlignment = .center
        startButton.backgroundColor = BearyColors.orange
        startButton.clipsToBounds = true
        startButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.md, left: BearySpace.xxl, bottom: BearySpace.md, right: BearySpace.xxl)
        startButton.accessibilityLabel = NSLocalizedString("composer.voice.start_recording", comment: "")
        startButton.addTarget(self, action: #selector(didTapStart), for: .touchUpInside)
        startButton.bearyAddPressFeedback()

        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        cancelButton.tintColor = BearyColors.ink
        cancelButton.backgroundColor = BearyColors.surface2
        cancelButton.clipsToBounds = true
        cancelButton.accessibilityLabel = NSLocalizedString("common.cancel", comment: "")
        cancelButton.addTarget(self, action: #selector(didTapCancel), for: .touchUpInside)
        cancelButton.bearyAddPressFeedback()

        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.setImage(BearyIconImages.image(named: "icon_check", pointSize: 24), for: .normal)
        doneButton.tintColor = BearyColors.onBrand
        doneButton.backgroundColor = BearyColors.orange
        doneButton.clipsToBounds = true
        doneButton.accessibilityLabel = NSLocalizedString("composer.voice.done", comment: "")
        doneButton.addTarget(self, action: #selector(didTapDone), for: .touchUpInside)
        doneButton.bearyAddPressFeedback()

        let cancelCaption = captionLabel(NSLocalizedString("common.cancel", comment: ""))
        let doneCaption = captionLabel(NSLocalizedString("composer.voice.done", comment: ""))
        let cancelColumn = UIStackView(arrangedSubviews: [cancelButton, cancelCaption])
        cancelColumn.axis = .vertical
        cancelColumn.alignment = .center
        cancelColumn.spacing = BearySpace.xs
        let doneColumn = UIStackView(arrangedSubviews: [doneButton, doneCaption])
        doneColumn.axis = .vertical
        doneColumn.alignment = .center
        doneColumn.spacing = BearySpace.xs
        let buttonsSpacer = UIView()
        buttonsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        recordingButtonsRow.translatesAutoresizingMaskIntoConstraints = false
        recordingButtonsRow.axis = .horizontal
        recordingButtonsRow.alignment = .top
        recordingButtonsRow.addArrangedSubview(cancelColumn)
        recordingButtonsRow.addArrangedSubview(buttonsSpacer)
        recordingButtonsRow.addArrangedSubview(doneColumn)

        playerCardContainer.translatesAutoresizingMaskIntoConstraints = false
        transcribeButton.translatesAutoresizingMaskIntoConstraints = false
        transcribeButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        transcribeButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        transcribeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        transcribeButton.titleLabel?.numberOfLines = 0
        transcribeButton.titleLabel?.textAlignment = .center
        // 1pt 小描边走 deepOrangeText＋动态边框唯一写入口（规范 §7），
        // 深浅切换由集中重刷跟随，不再直写 CGColor＋手写 trait 重赋。
        transcribeButton.layer.bearyDynamicBorderColor = BearyColors.deepOrangeText
        transcribeButton.layer.borderWidth = 1
        transcribeButton.clipsToBounds = true
        transcribeButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.md, left: BearySpace.xxl, bottom: BearySpace.md, right: BearySpace.xxl)
        transcribeButton.addTarget(self, action: #selector(didTapTranscribe), for: .touchUpInside)
        transcribeButton.bearyAddPressFeedback()
        recordedStack.translatesAutoresizingMaskIntoConstraints = false
        recordedStack.axis = .vertical
        recordedStack.alignment = .fill
        recordedStack.spacing = BearySpace.lg
        recordedStack.addArrangedSubview(playerCardContainer)
        recordedStack.addArrangedSubview(transcribeButton)

        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.font = BearyDynamicType.secondaryFont()
        errorLabel.adjustsFontForContentSizeCategory = true
        errorLabel.textColor = BearyColors.destructiveText
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0

        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("composer.voice.retry", comment: ""), for: .normal)
        retryButton.setTitleColor(BearyColors.onBrand, for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.buttonFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.backgroundColor = BearyColors.orange
        retryButton.clipsToBounds = true
        retryButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.md, left: BearySpace.xxl, bottom: BearySpace.md, right: BearySpace.xxl)
        retryButton.accessibilityLabel = NSLocalizedString("composer.voice.retry", comment: "")
        retryButton.addTarget(self, action: #selector(didTapRetry), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()

        // 五钮套工厂统一规则：纵向 hugging 960 防内容栈余高拉伸。
        // 弹窗首帧 detent 偏高时余高曾全压到开始钮上，钮被拉成
        // 高条、圆角随高变大超过钮宽一半，橙底不渲染、白字压白
        // 底整颗看不见，高度落定才出现（Li 2026-12-23 真机复现，
        // #4274 只降定高优先级未治拉伸）。与其他弹窗操作共用单行下限。
        startButton.bearyApplyUnifiedButtonRules(minimumHeight: BearySheetChrome.listRowMinHeight)
        cancelButton.bearyApplyUnifiedButtonRules(minimumHeight: BearySheetChrome.listRowMinHeight)
        doneButton.bearyApplyUnifiedButtonRules(minimumHeight: BearySheetChrome.listRowMinHeight)
        transcribeButton.bearyApplyUnifiedButtonRules(minimumHeight: BearySheetChrome.listRowMinHeight)
        retryButton.bearyApplyUnifiedButtonRules(minimumHeight: BearySheetChrome.listRowMinHeight)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = BearyColors.onBrand
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        doneButton.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: doneButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: doneButton.centerYAnchor),
        ])

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = BearySpace.lg
        contentStack.addArrangedSubview(statusRow)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(elapsedLabel)
        contentStack.addArrangedSubview(curveView)
        contentStack.addArrangedSubview(recordedStack)
        contentStack.addArrangedSubview(errorLabel)
        contentStack.addArrangedSubview(startButton)
        contentStack.addArrangedSubview(recordingButtonsRow)
        contentStack.addArrangedSubview(retryButton)
        // 栈尾弹性 spacer：detent 偏高时余高落到这里（钮下方空白），
        // 不再拉伸标题／曲线／按钮。低 hugging 吃余高、抗压低可塌 0；
        // 各状态末位视图后 customSpacing 0，fitting 不多算一档距。
        let stackSpacer = UIView()
        stackSpacer.translatesAutoresizingMaskIntoConstraints = false
        stackSpacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        stackSpacer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        contentStack.addArrangedSubview(stackSpacer)
        for lastInState in [startButton, recordingButtonsRow, recordedStack, retryButton] {
            contentStack.setCustomSpacing(0, after: lastInState)
        }
        // Keep the voice controls reachable when a short detent cannot fit
        // both captions, the waveform and the full-size action row.
        let viewport = UIScrollView()
        viewport.translatesAutoresizingMaskIntoConstraints = false
        viewport.contentInsetAdjustmentBehavior = .never
        viewport.delaysContentTouches = false
        view.addSubview(viewport)
        viewport.addSubview(contentStack)
        NSLayoutConstraint.activate([
            viewport.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            viewport.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewport.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewport.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            listeningDot.widthAnchor.constraint(equalToConstant: 8),
            listeningDot.heightAnchor.constraint(equalToConstant: 8).bearyPriority998(),
            cancelButton.widthAnchor.constraint(equalToConstant: 56),
            doneButton.widthAnchor.constraint(equalToConstant: 56),
            titleLabel.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
            curveView.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            curveView.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
            recordedStack.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            recordedStack.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
            recordingButtonsRow.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor, constant: BearySpace.xxl),
            recordingButtonsRow.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor, constant: -BearySpace.xxl),
            contentStack.topAnchor.constraint(equalTo: viewport.contentLayoutGuide.topAnchor, constant: BearySpace.xxl),
            contentStack.leadingAnchor.constraint(equalTo: viewport.contentLayoutGuide.leadingAnchor, constant: BearySpace.xxl),
            contentStack.trailingAnchor.constraint(equalTo: viewport.contentLayoutGuide.trailingAnchor, constant: -BearySpace.xxl),
            contentStack.widthAnchor.constraint(equalTo: viewport.frameLayoutGuide.widthAnchor, constant: -BearySpace.xxl * 2),
            contentStack.bottomAnchor.constraint(equalTo: viewport.contentLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
            startButton.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            retryButton.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
        ])
        applyState(.idle, animated: false)
    }

    private func captionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        label.text = text
        return label
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        listeningDot.layer.cornerRadius = listeningDot.bounds.height / 2
        // 胶囊圆角按实高半值写，不写 999：真机 backgroundColor＋999
        // 背景不渲染，152 浅色下白字白图标压白底整颗看不见（深色靠
        // 白前景可见）；五钮同口径，字号长高时圆角跟高走。
        for button in [startButton, cancelButton, doneButton, transcribeButton, retryButton] {
            // 封顶钮宽一半：圆角超过宽一半时背景不渲染（与 999
            // 裁空同族），瞬态尺寸异常时钮也不消失。
            button.layer.cornerRadius = min(button.bounds.height, button.bounds.width) / 2
        }
        if let destination = morphDestination, let player = morphPlayer {
            let current = player.waveformPlotFrame(in: view)
            if abs(current.minX - destination.minX) > 1 || abs(current.minY - destination.minY) > 1
                || abs(current.width - destination.width) > 1 || abs(current.height - destination.height) > 1 {
                cancelVoiceMorph()
            }
        }
        updatePreferredContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
            || previousTraitCollection?.legibilityWeight != traitCollection.legibilityWeight {
            heightCache.invalidate()
        }
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        // bottomPadding＝顶距 xxl 24＋底边距 8，底空白 8＋16＝24
        // （原 xxxl+sm 含底距 16，底空白 32）。录好了加防塌下限
        // 216（顶 24＋标题约 24＋距 16＋播放卡 56＋距 16＋转文字
        // 56＋底空白 24）：过渡期量到塌陷值不自锁成一条，真机
        // 实测塌到约 55 只剩标题；内容真高超过下限时下限不生效。
        // 带缓存量高（与 #4266 六弹窗同口径）：状态切换在
        // applyState 末尾 invalidate 后重量，字号变化在
        // traitCollectionDidChange 里 invalidate；栈左右各留
        // xxl，fitting 按真实栈宽量（原按整 sheet 宽量，
        // 标题按宽 48 的假宽度测）。
        let stateCode: CGFloat
        switch state {
        case .idle: stateCode = 0
        case .recording: stateCode = 1
        case .processing: stateCode = 2
        case .recorded: stateCode = 3
        case .error: stateCode = 4
        }
        BearySystemSheet.applyCachedFittingContentSize(
            for: self, cache: heightCache,
            contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize * 100 + stateCode,
            segments: [BearySystemSheet.FittingSegment(contentStack, widthInset: BearySpace.xxl * 2)],
            bottomPadding: BearySpace.xxxl,
            extraBottomInset: extraBottomInset,
            minimumHeight: state == .recorded ? 160 + BearySheetChrome.listRowMinHeight : 0
        )
    }

    // MARK: - 状态

    /// 切三态：同一条线只改振幅模式，周围元素错峰淡入上浮；
    /// 弹窗高度随内容走（detent 刷新），减动效直切。
    func applyState(_ newState: State, animated: Bool = true) {
        state = newState
        // processing 短暂锁关闭，防停表回调还没到就被滑掉丢录音。
        isModalInPresentation = newState == .processing
        if newState == .processing {
            // Stop does not first flatten the hand-drawn curve or reflow the
            // recording buttons. The final layout follows the actual callback.
            frozenRecording = FrozenRecording(points: curveView.freezeForRecordedMorph(),
                frame: curveView.convert(curveView.bounds, to: view),
                owner: BearyDraftStore.currentAccountId, auth: SessionManager.shared.currentAuthEpoch,
                session: SessionManager.shared.currentSessionGeneration,
                clear: BearyCloudKitCheckpointStore.currentClearEpoch)
            cancelButton.isEnabled = false
            doneButton.isEnabled = false
            doneButton.imageView?.alpha = 0
            spinner.startAnimating()
            updateDotPulse()
            return
        }
        cancelButton.isEnabled = true
        doneButton.isEnabled = true
        doneButton.imageView?.alpha = 1
        spinner.stopAnimating()
        cancelVoiceMorph()
        // Avoid a second collapse animation fighting the geometric morph.
        curveHeightConstraint?.constant = newState == .recorded ? 0 : 72
        switch newState {
        case .idle:
            curveView.setIdle()
            titleLabel.text = NSLocalizedString("composer.voice.say_something", comment: "")
        case .recording:
            curveView.setRecording()
            recordingElapsed = 0
            elapsedLabel.text = BearyVoiceStore.formattedRecordingTime(0)
            if animated {
                UIAccessibility.post(notification: .announcement,
                                     argument: NSLocalizedString("composer.voice.recording_in_progress", comment: ""))
            }
        case .processing:
            break
        case .recorded:
            curveView.discardFrozenCurve()
            titleLabel.text = NSLocalizedString("composer.voice.recorded", comment: "")
            UIAccessibility.post(notification: .announcement,
                                 argument: NSLocalizedString("composer.voice.recorded", comment: ""))
            spinner.stopAnimating()
        case .error:
            curveView.setIdle()
            spinner.stopAnimating()
        }
        let visibility: [(UIView, Bool)] = [
            (statusRow, newState == .recording),
            (titleLabel, newState == .idle || newState == .recorded),
            (elapsedLabel, newState == .recording || newState == .processing),
            (curveView, newState != .recorded),
            (recordedStack, newState == .recorded),
            (errorLabel, newState == .error),
            (startButton, newState == .idle),
            (recordingButtonsRow, newState == .recording),
            (retryButton, newState == .error),
        ]
        let apply = {
            for (view, visible) in visibility {
                view.isHidden = !visible
                view.alpha = visible ? 1 : 0
            }
            self.view.layoutIfNeeded()
        }
        if animated, !UIAccessibility.isReduceMotionEnabled, view.window != nil {
            // 先把要出现的元素摆到下浮位，再错峰升起；线本身不动。
            for (view, visible) in visibility where visible && view !== curveView {
                view.isHidden = false
                view.alpha = 0
                view.transform = CGAffineTransform(translationX: 0, y: 10)
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.beginFromCurrentState, .curveEaseOut], animations: {
                apply()
                for (view, visible) in visibility where visible {
                    view.transform = .identity
                }
            }, completion: { [weak self] _ in
                // 动画被打断／状态连切时 alpha 可能卡在 0（真机待录
                // 开始钮占位在不渲染、录音中勾钮不见）：完成回调里
                // 按当前状态强制复位可见元素 alpha/transform；
                // 状态已切走则由新状态的动画负责，不回写旧态。
                guard let self = self, self.state == newState else { return }
                for (view, visible) in visibility {
                    view.isHidden = !visible
                    view.alpha = visible ? 1 : 0
                    view.transform = .identity
                }
                if newState == .recorded {
                    self.curveView.isHidden = true
                    self.curveView.alpha = 0
                }
                self.updatePreferredContentSize()
            })
        } else {
            for (view, _) in visibility { view.transform = .identity }
            apply()
        }
        updateDotPulse()
        // 显隐动画的 apply() 里 layout 已按旧曲线高量过一遍并
        // 进了缓存；此处曲线高已落到目标值，失效后重量才是
        // 真高（录好了不冻高、回未录不冻矮）。
        heightCache.invalidate()
        updatePreferredContentSize()
    }

    /// 录音中每帧：计时＋同一条线的振幅。
    func updateElapsed(_ seconds: TimeInterval, level: Float) {
        guard state == .recording else { return }
        recordingElapsed = seconds
        // 秒数没变不写 text：每帧写会触发布局＋量高，曲线跟着卡。
        let elapsedText = BearyVoiceStore.formattedRecordingTime(seconds)
        if elapsedLabel.text != elapsedText {
            elapsedLabel.text = elapsedText
        }
        curveView.pushLevel(level)
    }

    /// 录好了：播放卡（编辑器将要装进录音行的同一个视图）塞进
    /// 弹窗，真实 PCM 到齐后由最后一帧手绘曲线分段形变；
    /// 关闭时仍按原逻辑整卡飞进编辑器。
    func showRecorded(playerView: BearyVoicePlayerView, duration: Int) {
        for subview in playerCardContainer.subviews {
            subview.removeFromSuperview()
        }
        playerCardContainer.addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: playerCardContainer.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: playerCardContainer.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: playerCardContainer.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: playerCardContainer.bottomAnchor),
        ])
        let minutes = max(1, Int((Double(duration) / 60).rounded()))
        let title = String(format: NSLocalizedString("transcript.convert_format", comment: ""), minutes)
        transcribeButton.setTitle(title, for: .normal)
        transcribeButton.accessibilityLabel = title
        let frozen = state == .processing ? frozenRecording : nil
        applyState(.recorded, animated: false)
        view.layoutIfNeeded()
        // No effect can hold a save, disable the recorded controls or
        // fabricate bars. Only a successful manual recording can morph.
        guard let frozen, frozen.isCurrent(), !frozen.points.isEmpty, !frozen.frame.isEmpty,
              view.window != nil, playerView.canPresentWaveform(),
              !UIAccessibility.isReduceMotionEnabled else { return }
        let overlay = BearyVoiceMorphOverlay(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.hold(points: frozen.points, source: frozen.frame)
        view.addSubview(overlay)
        self.voiceMorph = overlay
        self.morphPlayer = playerView
        overlay.onFinished = { [weak self] in self?.cancelVoiceMorph() }
        playerView.prepareRecordingMorph(onCancel: { [weak self] in self?.cancelVoiceMorph() },
            onPeaks: { [weak self, weak playerView] peaks in
                guard let self, let playerView, self.state == .recorded,
                      frozen.isCurrent(), playerView.canPresentWaveform(),
                      self.voiceMorph === overlay else { return }
                let destination = playerView.waveformPlotFrame(in: self.view)
                guard overlay.begin(peaks: peaks, destination: destination) else { return }
                self.morphDestination = destination
                self.morphTimeout?.cancel()
                self.morphTimeout = nil
            })
        // Slow/unreadable PCM must not leave the old recording line on top.
        // The actual player remains immediately interactive underneath it.
        guard voiceMorph === overlay else { return }
        if morphDestination == nil {
            let timeout = DispatchWorkItem { [weak self, weak overlay] in
                guard let self, self.voiceMorph === overlay,
                      self.morphDestination == nil else { return }
                self.cancelVoiceMorph()
            }
            morphTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + BearyMotion.normal, execute: timeout)
        }
    }

    private func cancelVoiceMorph() {
        frozenRecording = nil
        morphTimeout?.cancel()
        morphTimeout = nil
        voiceMorph?.cancel()
        voiceMorph = nil
        morphDestination = nil
        let player = morphPlayer
        morphPlayer = nil
        player?.endRecordingMorph()
    }

    @objc private func cancelVoiceMorphForSafety() {
        cancelVoiceMorph()
        if state == .processing || state == .recorded { curveView.discardFrozenCurve() }
    }

    /// 失败／太短：线拉平，原因摆明，重试或下滑关闭。
    /// 麦克风被拒（opensSettings）钮改跳系统设置，不让重试死循环。
    func showError(message: String, opensSettings: Bool = false) {
        errorOpensSettings = opensSettings
        errorLabel.text = message
        let title = NSLocalizedString(
            opensSettings ? "settings.privacy.open_system_settings" : "composer.voice.retry",
            comment: "")
        retryButton.setTitle(title, for: .normal)
        retryButton.accessibilityLabel = title
        applyState(.error)
    }

    /// 去系统设置授权后回前台：已授权就回未录态可直接开录，
    /// 不停在「去系统设置」死循环。
    @objc private func appWillEnterForeground() {
        guard state == .error, errorOpensSettings,
              AVAudioSession.sharedInstance().recordPermission == .granted else { return }
        errorOpensSettings = false
        applyState(.idle)
    }

    /// 播放卡当前在窗口里的位置（飞进编辑器的起点）。
    func playerCardFrameInWindow() -> CGRect? {
        guard let window = view.window, !playerCardContainer.bounds.isEmpty else { return nil }
        return playerCardContainer.convert(playerCardContainer.bounds, to: window)
    }

    @objc private func reduceMotionChangedForDotPulse() {
        if UIAccessibility.isReduceMotionEnabled { cancelVoiceMorph() }
        updateDotPulse()
    }

    private func updateDotPulse() {
        listeningDot.layer.removeAnimation(forKey: "bearyListeningPulse")
        listeningDot.alpha = 1
        guard state == .recording, !UIAccessibility.isReduceMotionEnabled else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        listeningDot.layer.add(pulse, forKey: "bearyListeningPulse")
    }

    // MARK: - 动作

    @objc private func didTapStart() {
        guard state == .idle else { return }
        applyState(.recording)
        onStart?()
    }

    @objc private func didTapDone() {
        guard state == .recording else { return }
        applyState(.processing)
        onStop?()
    }

    @objc private func didTapCancel() {
        guard state == .recording else { return }
        // 已录超 10 秒：取消先确认，防误点丢长录音；继续录音则原样接着录。
        guard recordingElapsed > 10 else {
            onCancelRecording?()
            applyState(.idle)
            return
        }
        BearyConfirmSheet.show(from: self,
            title: NSLocalizedString("composer.voice.discard_title", comment: ""),
            message: NSLocalizedString("composer.voice.discard_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.voice.discard_action", comment: ""), style: .destructive) { [weak self] in
                    guard let self = self, self.state == .recording else { return }
                    self.onCancelRecording?()
                    self.applyState(.idle)
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.voice.keep_recording", comment: ""), style: .cancel),
            ])
    }

    @objc private func didTapRetry() {
        guard state == .error else { return }
        if errorOpensSettings {
            BearySystemSettings.open()
            return
        }
        applyState(.recording)
        onRetry?()
    }

    @objc private func didTapTranscribe() {
        guard state == .recorded else { return }
        onTranscribe?()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelVoiceMorph()
        guard isBeingDismissed else { return }
        if state == .recording {
            // 录音中下滑关闭＝取消，不留半截录音。
            onCancelRecording?()
            state = .idle
        }
        onWillDismiss?()
    }
}

/// 语音播放行（编辑器附件行与详情页共用，Audio Player 结构，见文件头注释；
/// Li 2026-12-08 定按干净预览做，2026-12-14 补动态图标与波形进度）：
/// 轻底圆形播放钮（原播放／暂停切换）＋真实采样波形（已播段墨色）
/// ＋左右时长（当前在左、总时长在右，均 00:12）；播本地文件
/// （AVAudioPlayer）。播放态（播／停、进度、时长）集中在本行内部
/// 管理，编辑器与详情页共用同一组件、不各自管态。
/// 视觉按 Beary 的干净版来：轻底圆＋墨色官方手绘图标，深浅两档都对比正确；行底 surface2、墨色字、系统字体。
/// 圆与波形自绘，不走 backgroundColor＋999 圆角（真机 143 不渲染）。
final class BearyVoicePlayerView: UIView, AVAudioPlayerDelegate {
    static let minimumHeight: CGFloat = 56

    static func hasCandidate(_ entry: Entry) -> Bool {
        entry.voiceKey?.isEmpty == false || entry.voiceDuration != nil || entry.voiceFileExtension?.isEmpty == false
    }

    // .custom 承接点按；圆与图标是子视图自绘（旧 .system 配置自绘
    // 与 999 圆角背景在真机都不渲染，2026-12-13/14 两次实证）。
    private let playButton = UIButton(type: .custom)
    private let playBadge = BearyVoiceIconBadgeView(fillColor: BearyColors.hov, iconTint: BearyColors.ink, iconName: "icon_play")
    private let track = BearyVoiceSeekTrack(frame: .zero)
    private let currentLabel = UILabel()
    private let durationLabel = UILabel()
    private var player: AVAudioPlayer?
    private struct SavedPlaybackProof {
        let publication: Int
        let trash: Int
        let tombstones: Int
        func current() -> Bool {
            !BearySettingsViewController.hasUnresolvedLocalClear
                && BearyPeoplePublicationFence.shared.current() == publication
                && BearyTrashSyncStore.currentWriteSequence() == trash
                && BearyTombstoneStore.currentPeopleExposureRevision() == tombstones
        }
    }

    private struct PlaybackSource {
        let url: URL
        let identity: BearyDraftImageStore.VideoFileFingerprint
        let owner: Int
        let auth: Int
        let session: Int
        let clear: Int
        let purge: Int
        let savedEntry: Entry?

        let draft: BearyVoiceRecorder.DraftPlayback?

        static func confirmedOwner(verifyGuestCredential: Bool = true) -> Int? {
            let session = SessionManager.shared
            if let id = session.currentUser?.id {
                // Confirmed local profile may be offline; never turn local
                // playback into a remote authentication request.
                return BearyDraftStore.currentAccountId == id ? id : nil
            }
            // A resolved guest is already a confirmed display owner. Only
            // explicit playback (and unresolved onboarding) needs the full
            // Keychain/cookie guest proof, not every idle card.
            guard (verifyGuestCredential || !session.identityResolved || session.authUnknown)
                    ? session.isConfirmedLocalGuest : true else { return nil }
            return BearyDraftStore.currentAccountId == SessionManager.localAccountId ? SessionManager.localAccountId : nil
        }

        func current(verifyGuestCredential: Bool = true, requireClear: Bool = true) -> Bool {
            if let draft {
                return savedEntry == nil && draft.owner == owner && draft.url == url
                    && draft.identity == identity && draft.current()
            }
            return (!requireClear || !BearySettingsViewController.hasUnresolvedLocalClear)
                && Self.confirmedOwner(verifyGuestCredential: verifyGuestCredential) == owner
                && auth == SessionManager.shared.currentAuthEpoch
                && session == SessionManager.shared.currentSessionGeneration
                && clear == BearyCloudKitCheckpointStore.currentClearEpoch
                && purge == BearyEntrySync.shared.purgeGeneration(forAccountId: owner)
                && BearyDraftImageStore.VideoFileFingerprint.read(url) == identity
        }

        /// All worker authority reads use synchronized existing generations.
        /// Main additionally checks actual draft bucket, guest credential,
        /// original caller access and UIWindow/scroll ancestry.
        func workerAuthorityCurrent() -> Bool {
            let manager = SessionManager.shared
            if let draft { return draft.authority.workerCurrent() }
            return (manager.currentUser?.id ?? SessionManager.localAccountId) == owner
                && manager.currentAuthEpoch == auth
                && manager.currentSessionGeneration == session
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
                && BearyEntrySync.shared.purgeGeneration(forAccountId: owner) == purge
        }

        /// Only on a user's actual playback or seek action, off-main. The current
        /// unique primary must still own these bytes and the original
        /// privacy context. A missing/corrupt/trashed record grants nothing.
        func proveSaved(cancelled: () -> Bool = { false },
                        verifyHash: ((URL) -> String?)? = nil) -> SavedPlaybackProof? {
            guard !cancelled(), let expected = savedEntry, let id = expected.id, !id.isEmpty,
                  let publication = BearyPeoplePublicationFence.shared.current() else { return nil }
            let proof = SavedPlaybackProof(publication: publication,
                trash: BearyTrashSyncStore.currentWriteSequence(),
                tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
            guard proof.current(), let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: owner),
                  !cancelled(), let trashed = BearyTrashSyncStore.strictPeopleTrashIds(accountId: owner,
                    expectedSequence: proof.trash, expectedPublication: publication),
                  !blocked.contains(id), !trashed.contains(id), !cancelled(),
                  let rows = BearyEntrySyncStore.strictReceiptEntries(accountId: owner, matching: [id]),
                  rows.count == 1, let actual = rows.first,
                  actual.isMine != false, !actual.isPlaceholder,
                  actual.authorId == nil || actual.authorId == owner,
                  actual.voiceKey == expected.voiceKey,
                  actual.voiceDuration == expected.voiceDuration,
                  actual.voiceFileExtension == expected.voiceFileExtension,
                  actual.archived == nil || actual.archived == 0 || actual.archived == 1,
                  actual.faceLocked == nil || actual.faceLocked == 0 || actual.faceLocked == 1,
                  actual.isArchived == expected.isArchived,
                  actual.isFaceLocked == expected.isFaceLocked,
                  actual.faceLockedAt == expected.faceLockedAt,
                  BearyDraftImageStore.VideoFileFingerprint.read(url) == identity else { return nil }
            guard !cancelled() else { return nil }
            if let hash = actual.voiceKey, BearyCloudKitSync.isContentHash(hash) {
                if let verifyHash {
                    guard verifyHash(url) == hash else { return nil }
                } else {
                    guard BearyDiaryAttachmentStore.fileHash(at: url) == hash else { return nil }
                }
            }
            guard !cancelled(), proof.current(), BearyDraftImageStore.VideoFileFingerprint.read(url) == identity else { return nil }
            return proof
        }
    }
    private var playbackSource: PlaybackSource?
    private var activeSavedProof: SavedPlaybackProof?
    private var waveformProof: SavedPlaybackProof?
    private var waveformTask: BlockOperation?
    private var waveformAttempted = false
    private var waveformVisibilityTimer: Timer?
    private var waveformSuspended = false
    private var waveformGeneration = 0
    private var waveformObservers: [NSObjectProtocol] = []
    private var attachmentGeneration = 0
    private var durationVerified = false
    private var pendingSeekFraction: CGFloat?
    private var morphCancel: (() -> Void)?
    private var morphPeaks: (([CGFloat]) -> Void)?
    private static let waveformQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "beary.voice.display-samples"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()
    private var bindingGeneration = 0
    private var pendingPlayback: Int?
    private var playbackOperation = 0
    /// Recheck the callers' existing diary-lock policy before playback. No
    /// new access grant is created by preparing a decoder.
    private var mayAccessSource: (() -> Bool)?
    /// 多选态点按只点选不播放（卡片 configure 注入，与视频 shouldPlay 同口径）。
    var shouldPlay: (() -> Bool)?
    private var duration: TimeInterval = 0
    private var progressTimer: Timer?
    private var isPlaying = false
    private var ownerObservers: [NSObjectProtocol] = []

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
        currentLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 13)
        currentLabel.adjustsFontForContentSizeCategory = true
        currentLabel.textColor = BearyColors.ink
        currentLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 13)
        durationLabel.adjustsFontForContentSizeCategory = true
        durationLabel.textColor = BearyColors.gray
        durationLabel.text = BearyVoiceStore.formattedRecordingTime(0)
        let reservedTimeFont = durationLabel.font ?? UIFont.preferredFont(forTextStyle: .caption1)
        durationLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: ceil(
            (BearyVoiceStore.formattedRecordingTime(0) as NSString).size(withAttributes: [.font: reservedTimeFont]).width)).isActive = true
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
        // The same existing plot and times now form one full-height seek
        // hit region, with a separate real 44-point play/pause button.
        track.setContentHuggingPriority(.defaultLow, for: .horizontal)
        track.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        timeStack.isUserInteractionEnabled = false
        timeStack.accessibilityElementsHidden = true
        track.addSubview(timeStack)
        track.addTarget(self, action: #selector(seekChanged), for: .valueChanged)
        track.shouldSeek = { [weak self] in self?.canSeek() == true }
        addSubview(playButton)
        addSubview(track)
        NSLayoutConstraint.activate([
            playButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.md),
            playButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 44),
            playButton.heightAnchor.constraint(equalToConstant: 44),
            playBadge.leadingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: 4),
            playBadge.trailingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: -4),
            playBadge.topAnchor.constraint(equalTo: playButton.topAnchor, constant: 4),
            playBadge.bottomAnchor.constraint(equalTo: playButton.bottomAnchor, constant: -4),
            timeStack.topAnchor.constraint(equalTo: track.topAnchor, constant: track.plotHeight + BearySpace.xs),
            timeStack.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            timeStack.trailingAnchor.constraint(equalTo: track.trailingAnchor),
            timeStack.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            track.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize),
            track.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: BearySpace.md),
            track.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.md),
            track.centerYAnchor.constraint(equalTo: centerYAnchor),
            // 播放条同口径最小 56，时间行大字号时随字长高。
            track.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.tightGap),
            track.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.tightGap),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight),
        ])
        isAccessibilityElement = false
        playButton.isAccessibilityElement = true
        accessibilityElements = [playButton, track]
        // 默认隐藏：调用方 configure 时才显现；无录音时不占位。
        isHidden = true
    }

    private func observePlaybackScope() {
        stopObservingPlaybackScope()
        // Only the actively playing row listens. Idle cards incur neither
        // observers nor player objects, and ordinary unlock state changes
        // do not hide or stop unrelated recordings.
        for name in [Notification.Name.bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyLocalClearDurableState.didBeginNotification,
                     .bearyPeoplePrivacySourcesDidChange, BearyDiaryLock.revealClearedNotification] {
            ownerObservers.append(NotificationCenter.default.addObserver(forName: name,
                object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isPlaying else { return }
                let ownerOrBytesInvalid = name == .bearyLocalDataDidClear
                    || name == BearyLocalClearDurableState.didBeginNotification
                    || self.playbackSource?.current() != true
                if ownerOrBytesInvalid || self.activeSavedProof?.current() == false
                    || self.mayAccessSource?() == false {
                    self.stopPlayback()
                    self.player?.delegate = nil
                    self.player = nil
                    // A different archive write may revoke the proof but
                    // must not permanently disable an otherwise valid row.
                    if ownerOrBytesInvalid { self.playbackSource = nil }
                    self.invalidateWaveform()
                }
            })
        }
    }

    private func stopObservingPlaybackScope() {
        ownerObservers.forEach { NotificationCenter.default.removeObserver($0) }
        ownerObservers.removeAll()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        waveformTask?.cancel()
        waveformVisibilityTimer?.invalidate()
        waveformObservers.forEach { NotificationCenter.default.removeObserver($0) }
        stopPlayback()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachmentGeneration &+= 1
        let attachment = attachmentGeneration
        if window != nil {
            if waveformObservers.isEmpty || (window?.windowScene?.activationState == .foregroundActive
                && UIApplication.shared.applicationState == .active) { waveformSuspended = false }
            if waveformTask != nil || waveformProof != nil || !track.peaks.isEmpty || track.suppressPlot {
                if !hasLiveWaveformContext() || waveformProof?.current() == false { invalidateWaveform() }
            }
            if let source = playbackSource, source.savedEntry == nil { ensureWaveformObservers() }
            setNeedsLayout()
        } else {
            // The existing same-view editor fly moves through a detached view
            // synchronously. No detached callback may deliver; a later attach
            // rechecks the original proof before showing retained samples.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window == nil, self.attachmentGeneration == attachment else { return }
                if self.playbackSource?.draft != nil { self.stopPlayback() }
                self.invalidateWaveform()
                self.waveformObservers.forEach { NotificationCenter.default.removeObserver($0) }
                self.waveformObservers.removeAll()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if waveformProof?.current() == false { invalidateWaveform() }
        if draftMetadataPending, let source = playbackSource, source.draft != nil,
           mayAccessSource?() == true, source.current() {
            draftMetadataPending = false
            requestBoundMetadata(source)
        }
        requestWaveformIfNeeded()
    }

    /// UI visibility is main-thread only. Intersect the actual plot with
    /// every clipped ancestor including scroll viewports, not just window.
    private func isWaveformVisible() -> Bool {
        guard let window, !window.isHidden, window.alpha > 0.01,
              !track.plotRect.isEmpty else { return false }
        var visible = track.convert(track.plotRect, to: window).intersection(window.bounds)
        var ancestor: UIView? = track
        while let view = ancestor {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if view.clipsToBounds || view is UIScrollView {
                visible = visible.intersection(view.convert(view.bounds, to: window))
            }
            guard !visible.isNull, !visible.isEmpty else { return false }
            if view === window { return true }
            ancestor = view.superview
        }
        return false
    }

    private func hasLiveWaveformContext(verifyGuestCredential: Bool = true) -> Bool {
        guard !waveformSuspended, UIApplication.shared.applicationState == .active,
              window?.windowScene?.activationState == .foregroundActive,
              isWaveformVisible(), let source = playbackSource else { return false }
        return source.current(verifyGuestCredential: verifyGuestCredential) && mayAccessSource?() != false
    }

    private func monitorWaveformVisibility() {
        waveformVisibilityTimer?.invalidate()
        // Only during actual sampling. Common modes cover scroll tracking
        // when the row still has a window despite leaving its viewport.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.hasLiveWaveformContext(verifyGuestCredential: false)
                || self.waveformProof?.current() == false {
                self.invalidateWaveform()
            }
        }
        waveformVisibilityTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopWaveformVisibilityMonitor() {
        waveformVisibilityTimer?.invalidate()
        waveformVisibilityTimer = nil
    }

    func canPresentWaveform() -> Bool {
        hasLiveWaveformContext()
            && (playbackSource?.savedEntry == nil || waveformProof?.current() == true)
    }

    private func ensureWaveformObservers() {
        guard window != nil, waveformObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyAPI.authEpochDidChange, BearyLocalClearDurableState.didBeginNotification,
                     .bearyPeoplePrivacySourcesDidChange, BearyDiaryLock.revealClearedNotification,
                     UIApplication.willResignActiveNotification] {
            waveformObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                if self.playbackSource?.draft != nil,
                   name == UIApplication.willResignActiveNotification || name == BearyDiaryLock.revealClearedNotification {
                    self.stopPlayback()
                }
                if name == UIApplication.willResignActiveNotification { self.waveformSuspended = true }
                self.invalidateWaveform()
                if !self.waveformSuspended { self.setNeedsLayout() }
            })
        }
        waveformObservers.append(center.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, UIAccessibility.isReduceMotionEnabled else { return }
            self.track.layer.removeAnimation(forKey: "beary.voice.waveform.fade")
            self.cancelRecordingMorph()
        })
        waveformObservers.append(center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let scene = note.object as? UIScene,
                  scene === self.window?.windowScene else { return }
            if self.playbackSource?.draft != nil { self.stopPlayback() }
            self.waveformSuspended = true
            self.invalidateWaveform()
        })
        waveformObservers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.waveformSuspended = self.window?.windowScene?.activationState != .foregroundActive
            self.setNeedsLayout()
        })
        waveformObservers.append(center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let scene = note.object as? UIScene,
                  scene === self.window?.windowScene else { return }
            self.waveformSuspended = UIApplication.shared.applicationState != .active
            self.setNeedsLayout()
        })
    }

    private func invalidateWaveform() {
        waveformGeneration &+= 1
        waveformTask?.cancel()
        waveformTask = nil
        stopWaveformVisibilityMonitor()
        // Revoked/failed work may retry on explicit intent but not layout.
        waveformAttempted = true
        resetPendingSeekDisplay()
        waveformProof = nil
        let hadPlot = !track.peaks.isEmpty || track.suppressPlot
        track.layer.removeAnimation(forKey: "beary.voice.waveform.fade")
        if !track.peaks.isEmpty { track.peaks = [] }
        cancelRecordingMorph()
        if hadPlot { track.layer.displayIfNeeded() }
    }

    private func resetPendingSeekDisplay() {
        guard pendingSeekFraction != nil else { return }
        pendingSeekFraction = nil
        let validPlayer = playbackSource?.current() == true
            && mayAccessSource?() != false
            && (playbackSource?.savedEntry == nil || activeSavedProof?.current() == true
                || waveformProof?.current() == true)
        updateProgress(seconds: validPlayer ? (player?.currentTime ?? 0) : 0)
    }

    private func requestWaveformIfNeeded(explicit: Bool = false) {
        // Strict saved-entry proof currently scans every actual day file.
        // Do not turn list appearance into repeated archive scans. An existing
        // recording gets the real seek line until deliberate play/seek grants
        // the same proof as actual playback. Newly recorded drafts can show
        // samples immediately under their original document binding.
        guard (!waveformAttempted || explicit), waveformTask == nil, track.peaks.isEmpty,
              let source = playbackSource, source.savedEntry == nil || explicit,
              hasLiveWaveformContext(),
              let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        waveformAttempted = true
        ensureWaveformObservers()
        let generation = waveformGeneration
        let binding = bindingGeneration
        let operation = BlockOperation()
        waveformTask = operation
        monitorWaveformVisibility()
        let confirmed = waveformProof?.current() == true ? waveformProof : nil
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation else { return }
            let authorityCurrent = {
                !operation.isCancelled && source.workerAuthorityCurrent()
                    && BearyLocalClearDurableState.acceptsLocalMutation(readTicket)
            }
            guard authorityCurrent() else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.waveformGeneration == generation,
                          self.bindingGeneration == binding else { return }
                    self.invalidateWaveform()
                }
                return
            }
            // Saved rows require the exact existing strict primary and
            // privacy/byte proof; uncommitted recordings use their original
            // local owner/file binding. No new storage or unlock authority.
            let proof: SavedPlaybackProof?
            if source.savedEntry == nil {
                proof = nil
            } else if let confirmed, confirmed.current() {
                proof = confirmed
            } else {
                proof = source.proveSaved(cancelled: {
                    !authorityCurrent()
                }, verifyHash: { url in
                    BearyVoiceWaveform.hashFile(url) {
                        authorityCurrent()
                            && BearyDraftImageStore.VideoFileFingerprint.read(url) == source.identity
                    }
                })
            }
            let isCurrent = {
                authorityCurrent()
                    && (source.savedEntry == nil || proof?.current() == true)
                    && BearyDraftImageStore.VideoFileFingerprint.read(source.url) == source.identity
            }
            if isCurrent() {
                // The pending seek line can apply the moment real duration
                // and saved ownership have been proved, even before samples.
                DispatchQueue.main.async { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled,
                          self.waveformGeneration == generation, self.bindingGeneration == binding,
                          BearyLocalClearDurableState.acceptsLocalMutation(readTicket),
                          self.hasLiveWaveformContext(),
                          source.savedEntry == nil || proof?.current() == true else { return }
                    self.waveformProof = proof
                    self.applyPendingSeekIfAdmitted()
                }
            }
            let peaks = BearyVoiceWaveform.samplePCM(source.url, isCurrent: isCurrent)
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, let operation, self.waveformGeneration == generation,
                      self.bindingGeneration == binding else { return }
                self.waveformTask = nil
                self.stopWaveformVisibilityMonitor()
                guard !operation.isCancelled, self.hasLiveWaveformContext(), isCurrent() else {
                    self.invalidateWaveform()
                    return
                }
                self.waveformProof = proof
                if !peaks.isEmpty, self.track.peaks.isEmpty, self.morphPeaks == nil {
                    let fade = CATransition()
                    fade.type = .fade
                    // Reduce Motion: the approved short crossfade stays below 0.15s;
                    // ordinary delivery keeps micro, and a recording morph owns its own transition.
                    fade.duration = BearyMotion.animated(true) ? BearyMotion.micro : BearyMotion.fast
                    self.track.layer.add(fade, forKey: "beary.voice.waveform.fade")
                }
                self.track.peaks = peaks
                if !peaks.isEmpty { self.morphPeaks?(peaks) }
                self.applyPendingSeekIfAdmitted()
            }
        }
        Self.waveformQueue.addOperation(operation)
    }

    func waveformPlotFrame(in host: UIView) -> CGRect {
        track.convert(track.plotRect, to: host)
    }

    func prepareRecordingMorph(onCancel: @escaping () -> Void, onPeaks: @escaping ([CGFloat]) -> Void) {
        guard canPresentWaveform() else { onCancel(); return }
        morphCancel = onCancel
        morphPeaks = onPeaks
        track.suppressPlot = true
        if !track.peaks.isEmpty { onPeaks(track.peaks) }
        else { requestWaveformIfNeeded() }
    }

    func endRecordingMorph() {
        morphCancel = nil
        morphPeaks = nil
        track.suppressPlot = false
    }

    private func cancelRecordingMorph() {
        let callback = morphCancel
        endRecordingMorph()
        callback?()
    }

    /// 配本地录音文件＋录音名：成功返回 true 并显示；文件坏了返回 false
    /// （调用方按无录音处理，不留空行）。录音名只进无障碍文案，
    /// 行面按预览只留播放钮＋曲线＋时长，不再单占一行。
    @discardableResult
    func configure(fileURL: URL, name: String, ownerAccountId: Int? = BearyDraftStore.currentAccountId,
                   durationHint: TimeInterval? = nil, savedEntry: Entry? = nil,
                   mayAccess: (() -> Bool)? = nil) -> Bool {
        clear()
        guard let owner = PlaybackSource.confirmedOwner(verifyGuestCredential: false), ownerAccountId == owner,
              fileURL.isFileURL, BearyVoiceStore.supportedExtensions.contains(fileURL.pathExtension.lowercased()),
              let identity = BearyDraftImageStore.VideoFileFingerprint.read(fileURL) else { return false }
        let source = PlaybackSource(url: fileURL, identity: identity, owner: owner,
            auth: SessionManager.shared.currentAuthEpoch,
            session: SessionManager.shared.currentSessionGeneration,
            clear: BearyCloudKitCheckpointStore.currentClearEpoch,
            purge: BearyEntrySync.shared.purgeGeneration(forAccountId: owner), savedEntry: savedEntry, draft: nil)
        return bind(source, durationHint: durationHint, mayAccess: mayAccess)
    }

    func configureNewDraft(_ proof: BearyVoiceRecorder.DraftPlayback, fileURL: URL,
                           ownerAccountId: Int?, durationHint: TimeInterval,
                           mayAccess: @escaping () -> Bool) -> Bool {
        clear()
        guard proof.owner == ownerAccountId, proof.url == fileURL else { return false }
        let source = PlaybackSource(url: fileURL, identity: proof.identity, owner: proof.owner,
            auth: proof.authority.auth, session: proof.authority.session,
            clear: proof.authority.clear, purge: proof.authority.purge,
            savedEntry: nil, draft: proof)
        return bind(source, durationHint: durationHint, mayAccess: mayAccess)
    }

    // Never leave the removed row with a playable source or an active decoder.
    private var suspendedDraft: PlaybackSource?
    private var wasDraftBinding = false

    func suspendNewDraftForUndo() {
        guard let source = playbackSource, source.draft != nil else { return }
        stopPlayback()
        bindingGeneration &+= 1
        invalidateWaveform()
        player?.delegate = nil
        player = nil
        draftMetadataPending = !durationVerified
        suspendedDraft = source
        playbackSource = nil
    }

    func restoreNewDraftForUndo() -> Bool {
        guard let source = suspendedDraft else { return !wasDraftBinding }
        guard source.current(), playbackSource == nil else { return false }
        suspendedDraft = nil
        playbackSource = source
        waveformAttempted = false
        return true
    }

    func revokeNewDraftPlayback() {
        if playbackSource?.draft != nil || suspendedDraft != nil { clear() }
    }

    private func bind(_ source: PlaybackSource, durationHint: TimeInterval?, mayAccess: (() -> Bool)?) -> Bool {
        // Keep the bound local audio row even when a prior clear remains
        // unresolved; user playback and decoder creation remain denied.
        if let draft = source.draft {
            guard draft.current(requireForeground: false) else { return false }
        } else {
            guard source.current(verifyGuestCredential: false, requireClear: false) else { return false }
        }
        wasDraftBinding = source.draft != nil
        playbackSource = source
        mayAccessSource = mayAccess
        let hint = durationHint.flatMap { $0.isFinite && $0 > 0 && $0 < Double(Int.max / 10) ? $0 : nil }
        duration = hint ?? 0
        durationLabel.text = hint.map { BearyVoiceStore.formattedRecordingTime($0) } ?? "--:--"
        durationVerified = false
        updateProgress(seconds: 0, refreshDuration: true)
        setPlaying(false, animated: false)
        isHidden = false
        waveformSuspended = false
        waveformAttempted = false
        if source.savedEntry == nil { ensureWaveformObservers() }
        requestWaveformIfNeeded()
        if source.draft != nil {
            draftMetadataPending = true
            setNeedsLayout()
        } else {
            requestBoundMetadata(source)
        }
        return true
    }

    private var draftMetadataPending = false

    private func requestBoundMetadata(_ source: PlaybackSource) {
        let fileURL = source.url
        let identity = source.identity
        let generation = bindingGeneration
        if let cached = BearyVoiceStore.cachedPlaybackDuration(of: fileURL, identity: identity) {
            applyDuration(cached)
        } else {
            BearyVoiceStore.requestPlaybackMetadata(of: fileURL) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.bindingGeneration == generation,
                          self.playbackSource?.current(verifyGuestCredential: false) == true, self.player == nil,
                          source.draft == nil || self.mayAccessSource?() == true,
                          let result, result.identity == identity else { return }
                    self.applyDuration(result.duration)
                }
            }
        }
    }

    /// Playback display only. Header estimates must not initialize a
    /// transcript or alter its existing fingerprint/quota/recognition state.
    private func applyDuration(_ seconds: TimeInterval) {
        duration = seconds
        durationVerified = true
        durationLabel.text = BearyVoiceStore.formattedRecordingTime(seconds)
        updateProgress(seconds: player?.currentTime ?? 0, refreshDuration: true)
        applyPendingSeekIfAdmitted()
    }

    /// 停播并回到开头（复用／离页时调；已弹出的播放不受影响，
    /// 本视图只播本地文件，不弹系统播放器）。
    func stopPlayback() {
        pendingPlayback = nil
        pendingSeekFraction = nil
        activeSavedProof = nil
        stopObservingPlaybackScope()
        cancelRecordingMorph()
        progressTimer?.invalidate()
        progressTimer = nil
        let wasPlaying = isPlaying
        player?.stop()
        player?.currentTime = 0
        if isPlaying {
            setPlaying(false, animated: false)
        }
        updateProgress(seconds: 0)
        // 播放中被停（离页／复用）：会话类别还原 .ambient，不留
        // .playback 让后续音效不跟静音键；没在播不碰会话。
        if wasPlaying { BearySoundPlayer.restoreAmbientSession() }
    }

    /// 复用清理：停播＋隐藏，调用方再配新文件。
    func clear() {
        suspendedDraft = nil
        draftMetadataPending = false
        stopPlayback()
        bindingGeneration &+= 1
        invalidateWaveform()
        waveformObservers.forEach { NotificationCenter.default.removeObserver($0) }
        waveformObservers.removeAll()
        player?.delegate = nil
        player = nil
        playbackSource = nil
        mayAccessSource = nil
        duration = 0
        durationVerified = false
        isHidden = true
    }

    override func accessibilityActivate() -> Bool {
        attemptPlayback()
    }

    @objc private func didTapPlay() {
        _ = attemptPlayback()
    }

    private func attemptPlayback() -> Bool {
        cancelRecordingMorph()
        guard let source = playbackSource, shouldPlay?() != false else { return false }
        guard source.current(), mayAccessSource?() != false else {
            stopPlayback()
            invalidateWaveform()
            return false
        }
        if isPlaying, let player {
            player.pause()
            updateProgress(seconds: player.currentTime)
            stopObservingPlaybackScope()
            BearySoundPlayer.restoreAmbientSession()
            setPlaying(false, animated: true)
            progressTimer?.invalidate()
            progressTimer = nil
            return true
        }
        if pendingPlayback != nil {
            // A second tap cancels the still-pending user action instead of
            // letting its late proof start an unwanted playback.
            pendingPlayback = nil
            playbackOperation &+= 1
            return true
        }
        if source.savedEntry != nil {
            let generation = bindingGeneration
            playbackOperation &+= 1
            let operation = playbackOperation
            pendingPlayback = operation
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let proof = source.proveSaved()
                DispatchQueue.main.async {
                    guard let self, self.bindingGeneration == generation,
                          self.pendingPlayback == operation else { return }
                    self.pendingPlayback = nil
                    guard self.window != nil, source.current(), self.shouldPlay?() != false,
                          self.mayAccessSource?() != false,
                          let proof, proof.current() else {
                        self.showPlaybackFailure()
                        return
                    }
                    _ = self.startPlayback(source, proof: proof)
                }
            }
            return true
        }
        return startPlayback(source, proof: nil)
    }

    private func startPlayback(_ source: PlaybackSource, proof: SavedPlaybackProof?) -> Bool {
        guard source.current(), proof?.current() != false, mayAccessSource?() != false else { return false }
        // Construct/prepare only on the first admitted playback action for
        // this bound source. No delayed callback can start a recycled row.
        let selectedPlayer: AVAudioPlayer
        let needsPreparation: Bool
        if let player {
            selectedPlayer = player
            needsPreparation = false
        } else {
            guard let created = try? AVAudioPlayer(contentsOf: source.url),
                  created.duration.isFinite, created.duration > 0,
                  created.duration < Double(Int.max / 10),
                  source.current(), mayAccessSource?() != false else {
                showPlaybackFailure()
                return false
            }
            applyDuration(created.duration)
            created.delegate = self
            selectedPlayer = created
            player = created
            needsPreparation = true
        }
        guard source.current(), proof?.current() != false, mayAccessSource?() != false else {
            stopPlayback()
            return false
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Keep existing fallback: a local AVAudioPlayer may still play.
        }
        if selectedPlayer.currentTime >= duration {
            selectedPlayer.currentTime = 0
        }
        if let requested = pendingSeekFraction {
            selectedPlayer.currentTime = requested >= 1 ? 0 : Double(requested) * selectedPlayer.duration
            pendingSeekFraction = nil
        }
        guard source.current(), proof?.current() != false, mayAccessSource?() != false,
              (!needsPreparation || selectedPlayer.prepareToPlay()),
              source.current(), proof?.current() != false, mayAccessSource?() != false,
              selectedPlayer.play() else {
            selectedPlayer.stop()
            selectedPlayer.delegate = nil
            player = nil
            BearySoundPlayer.restoreAmbientSession()
            setPlaying(false, animated: true)
            showPlaybackFailure()
            return false
        }
        activeSavedProof = proof
        if let proof { waveformProof = proof }
        setPlaying(true, animated: true)
        updateProgress(seconds: selectedPlayer.currentTime)
        requestWaveformIfNeeded(explicit: true)
        observePlaybackScope()
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self = self, let player = self.player, self.isPlaying else { return }
            if let draft = self.playbackSource?.draft,
               !draft.authority.editorCurrent() || self.mayAccessSource?() != true {
                self.clear()
                return
            }
            // Avoid per-frame disk checks. Account/clear and reuse stop the
            // active player synchronously, checked below through observers.
            self.updateProgress(seconds: player.currentTime)
        }
        return true
    }

    private func showPlaybackFailure() {
        BearyToast.show(in: window ?? self, message: NSLocalizedString("composer.voice.play_failed", comment: ""))
    }

    private func canSeek() -> Bool {
        shouldPlay?() != false && hasLiveWaveformContext()
    }

    @objc private func seekChanged() {
        cancelRecordingMorph()
        guard canSeek() else { return }
        pendingSeekFraction = track.requestedFraction
        applyPendingSeekIfAdmitted()
        requestWaveformIfNeeded(explicit: true)
    }

    private func applyPendingSeekIfAdmitted() {
        guard let fraction = pendingSeekFraction, durationVerified, duration > 0,
              canSeek(), let source = playbackSource,
              source.savedEntry == nil || waveformProof?.current() == true || activeSavedProof?.current() == true else { return }
        let seconds = Double(fraction) * duration
        if let player {
            player.currentTime = seconds
            pendingSeekFraction = nil
            updateProgress(seconds: player.currentTime)
        } else {
            // Retain the selected position for actual decoder admission; no
            // seek gesture constructs a player or starts audio.
            updateProgress(seconds: seconds)
        }
    }

    // Matches currentLabel's initial 00:00. Only updateProgress changes it after setup.
    private var displayedSecond = 0

    private func updateProgress(seconds: TimeInterval, refreshDuration: Bool = false) {
        guard seconds.isFinite else { return }
        track.setProgress(duration > 0 ? CGFloat(seconds / duration) : 0)

        let second = BearyVoiceStore.displayedSecond(seconds)
        if second != displayedSecond {
            displayedSecond = second
            currentLabel.text = BearyVoiceStore.formattedRecordingTime(seconds)
        } else if !refreshDuration {
            return
        }
        // Metadata can change the seek value even while paused at the same second.
        track.setTimeValue(currentLabel.text ?? "", duration: durationLabel.text ?? "")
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
        guard self.player === player, isPlaying else { return }
        if let draft = playbackSource?.draft, !draft.current() || mayAccessSource?() != true {
            clear()
            return
        }
        stopObservingPlaybackScope()
        setPlaying(false, animated: true)
        progressTimer?.invalidate()
        progressTimer = nil
        player.currentTime = 0
        updateProgress(seconds: 0)
        BearySoundPlayer.restoreAmbientSession()
    }
}

/// 卡片录音区共用渲染（时间线／日记卡同序：视频之后、图片条之前，
/// 与详情 renderVoice 同口径）：此前两类卡片根本没接录音条，带录音
/// 日记在首页整区不显示（2026-12-22 Li 真机反馈），只有详情／编辑器有。
/// 无语音字段直接清（不扫语音库目录，防每行 configure 主线程扫盘拖卡
/// 首页）；有字段才按详情同路取本地文件／物化哈希字节。上锁未揭示
/// 整区清，不渲染不播（与 bearyRenderVideo 同口径）。
func bearyRenderVoice(entry: Entry, into view: BearyVoicePlayerView) {
    if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
        view.clear()
        return
    }
    guard BearyVoicePlayerView.hasCandidate(entry),
          let url = BearyVoiceStore.audioURL(for: entry, accountId: BearyDraftStore.currentAccountId) else {
        view.clear()
        return
    }
    let name = (entry.title?.isEmpty == false)
        ? (entry.title ?? "")
        : NSLocalizedString("composer.voice.default_name", comment: "")
    if !view.configure(fileURL: url, name: name,
        durationHint: entry.voiceDuration.map { TimeInterval($0) }, savedEntry: entry, mayAccess: {
            !entry.isFaceLocked || BearyDiaryLock.isRevealed(entry: entry)
        }) {
        view.clear()
    }
}

// MARK: - 启动孤儿恢复
enum BearyVoiceRecovery {
    private static let queue = DispatchQueue(label: "beary.voice.recovery", qos: .utility)
    private static var startup: (Int, URL, BearyLocalClearDurableState.LocalMutationTicket)?

    // Called on main at editor action time and on local identity resolution.
    // Never consult cookies, credentials or a mutable session on the worker.
    static func localOwner() -> BearyRecordingRecovery.Owner? {
        guard Thread.isMainThread else { return nil }
        let session = SessionManager.shared
        return BearyRecordingRecovery.Owner.resolved(userId: session.currentUser?.id,
            identityResolved: session.identityResolved, authUnknown: session.authUnknown,
            expired: session.cloudSessionExpired, bucket: BearyDraftStore.currentAccountId)
    }

    static func runInBackground() {
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              let directory = BearyVoiceFileNaming.directory else { return }
        let launch = Date.nowMs
        startup = (launch, directory, ticket)
        queue.async {
            let worker = BearyRecordingRecovery(tmp: BearyPaths.temporary, directory: directory, ticket: ticket)
            worker.recoverLegacy()
        }
    }

    static func resumeForLocalOwner() {
        guard let (launch, directory, ticket) = startup, let owner = localOwner() else { return }
        queue.async {
            var worker = BearyRecordingRecovery(tmp: BearyPaths.temporary, directory: directory, ticket: ticket)
            worker.owner = owner
            worker.recoverReferences(before: launch)
        }
    }
}
