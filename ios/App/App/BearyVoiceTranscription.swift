import UIKit
import AVFoundation
import Speech

// ===== 语音转录 App 端 =====
// 界面定版（Li 批准）：录音条下固定一行约 44pt 入口，编辑器与详情同款，
// 行内轮换状态：未转「转成文字·约X分钟」→ 转录中（无百分比、无取消）→
// 失败「转录失败·重试」→ 已转好·查看；点查看展开可编辑转录区，底部
// 「插入到光标处」人工确认进正文，插入后不收起、变已插入。
// 配额：免费 30 分钟/月、单条 ≤10 分钟；Plus 180 分钟/月、单条 ≤60 分钟。
// 首次点转录弹独立同意框（录音离开设备发送转录、我们不留存），设置里
// 隐私页可撤销。结果独立字段 transcriptText（草稿 voice 项、Entry 与
// 本地 sidecar 三处同名），可编辑、进本地搜索，字数统计只算正文不动。
// 状态持久化：sidecar JSON 落在语音库目录（<key>.transcript.json，key 为
// 草稿期 voiceId、发布后 entryId），保存离开/杀进程不丢；幂等键在首次
// 发起前落盘，重试与杀进程后自动续跑都用同一键，不重复扣配额。
// 切分（OpenCode 执行定版）：App 切 60 秒/片、转 16k 单声道 WAV，
// 每片单独 POST 带 job_id + chunk_index 幂等键，服务端按字节算秒预扣；
// 失败只重试失败片且同 job_id 同 chunk_index（已成功片文本落盘保留）。
// 服务端契约（暂定，服务端子任务回报不同时以其为准）：
// POST /api/transcribe，multipart：file 文件（16k 单声道 WAV）+
// job_id + chunk_index + chunk_count + duration_seconds +
// idempotency_key（job_id-chunk_index）；登录态走现有会话
// cookie（共享 HTTPCookieStorage）+ Origin 头，与 BearyAPI 同口径；
// 回包 JSON 认 text / transcript / transcript_text 任一字段，
// quota.remaining_sec（秒）可选，换算成分钟存预判；错误按 error 码
// 精确分流：quota_exceeded 算配额、duration_too_long 算单条超限，
// 其余 429（限流/日预算/上游繁忙）按普通失败可重试。
// 游客未登录：入口行直接说清需登录，不假装能用。

/// 转录状态（落盘 rawValue；none 即未转）。
enum BearyTranscriptState: String, Codable {
    case none
    case transcribing
    case failed
    case done
}

/// 转录记录（sidecar 落盘；transcriptText 为独立字段，不进正文）。
struct BearyTranscriptRecord: Codable {
    var transcriptText: String? = nil
    var state: BearyTranscriptState = .none
    /// 幂等键：首次发起前生成落盘，整段重试/续跑不变。
    var idempotencyKey: String = UUID().uuidString
    /// 分段文本（nil = 该段未成功，重试只补这些段）。
    var segmentTexts: [String?] = []
    /// 分段时长（秒，切分计划落盘后重试沿用，不重新切）。
    var segmentDurations: [Double] = []
    /// 是否已插入正文（插入后展开区不收起，按钮变已插入）。
    var inserted: Bool = false
    /// 失败语义码（quota / too_long / other），行内文案据此分流。
    var failureCode: String? = nil
    /// 源音频指纹（大小+时长）：录音被替换后旧转录作废，不张冠李戴。
    var sourceFingerprint: String? = nil
    /// New confirmed recognition binds the actual source bytes. Legacy
    /// coarse fingerprints remain readable but cannot prove a new official
    /// diary-field promotion across a different recording.
    var sourceHash: String? = nil
    var attemptSourceHash: String? = nil
    /// 转录来源：ondevice（默认，手机本地识别）/ cloud（用户主动精修）。
    var source: String? = nil
    var updatedAt: Double = Date().timeIntervalSince1970
}

/// 配额档位（免费/Plus 两档，单条上限与月配额）。
enum BearyTranscriptQuota {
    static func isPlus() -> Bool {
        // 配额档位走功能门（含 7 天离线宽限），与视频时长等门控
        // 同口径：断网／/me 未回时老 Plus 不被降到免费档配额；
        // 展示皇冠仍走 isRealPlus，不受影响。
        BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
    }
    static func monthlyMinutes(isPlus: Bool) -> Int {
        isPlus ? BearyPlusGate.plusTranscriptMonthlyMinutes : BearyPlusGate.freeTranscriptMonthlyMinutes
    }
    static func singleLimitMinutes(isPlus: Bool) -> Int {
        isPlus ? BearyPlusGate.plusTranscriptSingleMinutes : BearyPlusGate.freeTranscriptSingleMinutes
    }
    /// 计费分钟：不足 1 分钟按 1 分钟（与「约X分钟」展示同口径）。
    static func billedMinutes(durationSeconds: Double) -> Int {
        max(1, Int(ceil(durationSeconds / 60)))
    }

    // 上次服务端回包带回的剩余分钟（按账号+自然月存；没有就不预判，
    // 等服务端拒了再在行内说清，不编造剩余量）。
    private static func remainingKey(accountId: Int) -> String {
        let parts = Calendar.current.dateComponents([.year, .month], from: Date())
        return "beary_transcript_remaining_\(accountId)_\(parts.year ?? 0)_\(parts.month ?? 0)"
    }
    static func knownRemainingMinutes(accountId: Int?) -> Int? {
        guard let accountId = accountId else { return nil }
        let key = remainingKey(accountId: accountId)
        guard UserDefaults.standard.object(forKey: key) != nil else { return nil }
        return UserDefaults.standard.integer(forKey: key)
    }
    static func storeRemainingMinutes(_ minutes: Int, accountId: Int?) {
        guard let accountId = accountId else { return }
        UserDefaults.standard.set(minutes, forKey: remainingKey(accountId: accountId))
    }
}

/// 首次同意（按账号存；设置隐私页可撤销，撤销后下次点转录再弹）。
enum BearyTranscriptConsent {
    private static func key(accountId: Int) -> String {
        "beary_transcript_consent_v1_\(accountId)"
    }
    static func hasConsented(accountId: Int?) -> Bool {
        guard let accountId = accountId else { return false }
        return UserDefaults.standard.bool(forKey: key(accountId: accountId))
    }
    static func setConsented(_ consented: Bool, accountId: Int?) {
        guard let accountId = accountId else { return }
        UserDefaults.standard.set(consented, forKey: key(accountId: accountId))
    }
}

/// sidecar 存取：语音库目录内 <key>.transcript.json（扩展名 json 不在
/// 语音支持列表里，audioURL 扫描不会误认）。
enum BearyTranscriptStore {
    // Serialize sidecar writers/receipts; the app's archive and voice-file
    // writers are still distinct authorities, not an atomic multi-file store.
    private static let lock = NSRecursiveLock()

    struct Receipt: Equatable {
        let path: String
        let key: String
        let fingerprint: String?
    }

    struct Snapshot {
        let record: BearyTranscriptRecord
        let receipt: Receipt
    }

    /// Read exact bytes or confirmed absence, never make a damaged file mean
    /// an empty transcript. No directory creation on the read path.
    static func snapshot(forKey key: String, accountId: Int?) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard !key.isEmpty, BearyVoiceStore.sanitizedId(key) == key,
              let dir = BearyVoiceStore.readOnlyDirectory(forAccount: accountId) else { return nil }
        let url = dir.appendingPathComponent("\(key).transcript.json")
        let receiptPath = url.standardizedFileURL.path
        do {
            guard url.isFileURL else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let data = try handle.readToEnd() else { return nil }
            guard let record = try? JSONDecoder().decode(BearyTranscriptRecord.self, from: data) else { return nil }
            return Snapshot(record: record, receipt: Receipt(path: receiptPath, key: key,
                fingerprint: BearyCrypto.sha256Hex(data)))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return Snapshot(record: BearyTranscriptRecord(), receipt: Receipt(path: receiptPath, key: key, fingerprint: nil))
        } catch { return nil }
    }

    static func receiptIsCurrent(_ receipt: Receipt, accountId: Int?) -> Bool {
        snapshot(forKey: receipt.key, accountId: accountId)?.receipt == receipt
    }

    /// Checked editor/recognition update. A stale sidecar receipt may not
    /// overwrite another editor, restore, deleted record, or a failed write.
    static func saveChecked(_ proposed: BearyTranscriptRecord, expected: Receipt, accountId: Int?,
                            authorized: () -> Bool) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard authorized(), receiptIsCurrent(expected, accountId: accountId),
              let url = fileURL(forKey: expected.key, accountId: accountId),
              url.standardizedFileURL.path == expected.path,
              BearyStoreSchema.mayWrite(to: url) else { return nil }
        var record = proposed
        record.updatedAt = Date().timeIntervalSince1970
        guard let data = BearyStoreSchema.encodeObject(record, encoder: JSONEncoder()),
              authorized() else { return nil }
        do {
            try data.writeAtomically(to: url)
            guard FileManager.default.contents(atPath: url.path) == data else { return nil }
            return Snapshot(record: record, receipt: Receipt(path: expected.path, key: expected.key,
                fingerprint: BearyCrypto.sha256Hex(data)))
        } catch { return nil }
    }
    private static func fileURL(forKey key: String, accountId: Int?) -> URL? {
        guard let dir = BearyVoiceStore.directory(forAccount: accountId) else { return nil }
        return dir.appendingPathComponent("\(BearyVoiceStore.sanitizedId(key)).transcript.json")
    }

    /// 已落盘 sidecar 文件（真备份收集用）：不存在回 nil，
    /// 不为收集而建目录／造空文件。
    static func conflictCopySidecarURL(forKey key: String, accountId: Int?) -> URL? {
        fileURL(forKey: key, accountId: accountId)
    }

    static func existingSidecarURL(forKey key: String, accountId: Int?) -> URL? {
        guard let url = fileURL(forKey: key, accountId: accountId),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    static func load(forKey key: String, accountId: Int?) -> BearyTranscriptRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL(forKey: key, accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BearyTranscriptRecord.self, from: data)
    }

    @discardableResult
    static func save(_ record: BearyTranscriptRecord, forKey key: String, accountId: Int?) -> Bool {
        var record = record
        record.updatedAt = Date().timeIntervalSince1970
        return write(record, forKey: key, accountId: accountId)
    }

    /// 备份恢复落盘：保留包内 updatedAt，不冒充本机新编辑
    /// （恢复覆盖判定按它与本机记录比新旧）。
    @discardableResult
    static func saveRestored(_ record: BearyTranscriptRecord, forKey key: String, accountId: Int?) -> Bool {
        write(record, forKey: key, accountId: accountId)
    }

    private static func write(_ record: BearyTranscriptRecord, forKey key: String, accountId: Int?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL(forKey: key, accountId: accountId) else { return false }
        guard BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(record, encoder: JSONEncoder()) else { return false }
        do {
            try data.writeAtomically(to: url)
            return FileManager.default.contents(atPath: url.path) == data
        } catch {
            return false
        }
    }

    static func delete(forKey key: String, accountId: Int?) {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL(forKey: key, accountId: accountId),
              BearyStoreSchema.mayWrite(to: url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 发布成功后随录音一起改名：voiceId → entryId（目标已存在先删，
    /// 即重录覆盖旧转录，与 BearyVoiceStore.adopt 同口径）。
    static func adopt(voiceId: String, toEntryId entryId: String, accountId: Int?) {
        lock.lock()
        defer { lock.unlock() }
        guard let source = fileURL(forKey: voiceId, accountId: accountId),
              let dest = fileURL(forKey: entryId, accountId: accountId),
              source != dest,
              FileManager.default.fileExists(atPath: source.path) else { return }
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.moveItem(at: source, to: dest)
    }

    static func permitsPublicationRetry(voiceId: String, toEntryId entryId: String, accountId: Int?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let destination = existingSidecarURL(forKey: entryId, accountId: accountId) else { return true }
        guard let source = existingSidecarURL(forKey: voiceId, accountId: accountId) else { return false }
        if source == destination { return true }
        guard let before = load(forKey: voiceId, accountId: accountId),
              let current = load(forKey: entryId, accountId: accountId) else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let expected = try? encoder.encode(before), let actual = try? encoder.encode(current) else { return false }
        return expected == actual
    }

    static func copyForCommit(voiceId: String, toEntryId entryId: String, accountId: Int?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let source = fileURL(forKey: voiceId, accountId: accountId),
              let dest = fileURL(forKey: entryId, accountId: accountId) else { return false }
        if source == dest || !FileManager.default.fileExists(atPath: source.path) { return true }
        guard let record = load(forKey: voiceId, accountId: accountId) else { return false }
        return write(record, forKey: entryId, accountId: accountId)
    }

    /// 搜索索引取转录文本（Entry.transcriptText 缺失时的兜底）。
    static func text(forKey key: String, accountId: Int?) -> String? {
        let text = load(forKey: key, accountId: accountId)?.transcriptText?
            .trimmed
        return (text?.isEmpty == false) ? text : nil
    }

    /// 源音频指纹：文件大小 + 时长（秒，取整）。同文件改名指纹不变，
    /// 换一段录音指纹必变（大小或时长至少一处不同；极端同大小同时长
    /// 的替换认不出来，属可接受误差，行内可手动重转前先删录音）。
    static func fingerprint(of url: URL, durationSeconds: Double) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        return "\(size)-\(Int(durationSeconds.rounded()))"
    }
}

/// 转录服务：切分 + 逐段上传。只补未成功段；任一段失败即停，
/// 已成功段文本已落盘，下次重试从失败段继续。
enum BearyTranscriptService {
    enum Failure: Error {
        case quotaExceeded
        case tooLong
        case unauthorized
        /// 服务端结果缓存已过期（410）：同 job 重放永远 410，
        /// 须换新幂等键整段重转，不能原样重试。
        case expired
        /// 本地 WAV 导出失败（源文件读不出/转换失败）：请求根本没发，
        /// 与服务端失败分开报，用户才知道重试前先确认录音还在。
        case exportFailed
        /// 同 key 已有转录在途（编辑器与详情同篇）：不是失败，
        /// 调用方保持转录中态并等它落盘，不许闪回失败。
        case busy
        case onDeviceUnavailable
        case persistenceFailed
        case superseded
        case other
    }

    /// 在途键（防编辑器与详情同篇同时续跑、双发同幂等键）。
    private static var inFlightKeys: Set<String> = []
    private static let inFlightLock = NSLock()

    static func isInFlight(key: String) -> Bool {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        return inFlightKeys.contains(key)
    }

    /// 跑完整转录（或续跑未完成段）。record 变更经 onRecordChanged
    /// 逐次落盘回调（调用方负责存 sidecar + 刷 UI，主线程回调）。
    enum Mode { case onDevice, cloud }

    static func transcribe(key: String,
                           audioURL: URL,
                           durationSeconds: Double,
                           accountId: Int?,
                           mode: Mode = .onDevice,
                           initialRecord: BearyTranscriptRecord,
                           authorized: @escaping () -> Bool,
                           onRecordChanged: @escaping (BearyTranscriptRecord) -> Bool,
                           completion: @escaping (Result<BearyTranscriptRecord, Failure>) -> Void) {
        inFlightLock.lock()
        guard !inFlightKeys.contains(key) else {
            inFlightLock.unlock()
            completion(.failure(.busy))
            return
        }
        inFlightKeys.insert(key)
        inFlightLock.unlock()

        Task {
            var record = initialRecord
            func finish(_ result: Result<BearyTranscriptRecord, Failure>) {
                inFlightLock.lock()
                inFlightKeys.remove(key)
                inFlightLock.unlock()
                DispatchQueue.main.async { completion(result) }
            }
            func publish() async -> Bool {
                let snapshot = record
                return await MainActor.run { authorized() && onRecordChanged(snapshot) }
            }
            func admitted() async -> Bool {
                await MainActor.run { authorized() }
            }
            guard await admitted() else { finish(.failure(.superseded)); return }
            let sourceHash = await Task.detached(priority: .userInitiated) {
                BearyDiaryAttachmentStore.fileHash(at: audioURL)
            }.value
            guard await admitted(), let sourceHash else { finish(.failure(.superseded)); return }
            if let previousHash = record.attemptSourceHash ?? record.sourceHash, previousHash != sourceHash {
                // A different recording cannot reuse successful segments or
                // claim a refined version of the previous recording.
                finish(.failure(.superseded))
                return
            }

            // A legacy partial job has no exact audio receipt. Its prior
            // text remains available, but do not fabricate provenance for
            // completed segments that may have come from another source.
            if record.attemptSourceHash == nil, record.segmentTexts.contains(where: { $0 != nil }) {
                finish(.failure(.persistenceFailed))
                return
            }
            record.attemptSourceHash = sourceHash
            // 切分计划：已有落盘计划沿用（重试不重新切、段界不变，
            // 已成功段文本才对得上）；没有才新切。
            record.source = mode == .onDevice ? "ondevice" : "cloud"
            // Existing job identity/segment receipts remain, but only
            // results of the matching source can be promoted as confirmed.
            if record.segmentDurations.isEmpty {
                record.segmentDurations = segmentPlan(audioURL: audioURL, durationSeconds: durationSeconds,
                                                      targetSeconds: mode == .onDevice ? 50 : 60)
                record.segmentTexts = Array(repeating: nil, count: record.segmentDurations.count)
            }
            if record.segmentTexts.count != record.segmentDurations.count {
                record.segmentTexts = Array(repeating: nil, count: record.segmentDurations.count)
            }
            record.state = .transcribing
            record.failureCode = nil
            guard await publish() else { finish(.failure(.persistenceFailed)); return }

            // 逐段导出 16k 单声道并上传，只补未成功段。
            var start = 0.0
            for index in record.segmentDurations.indices {
                let segmentDuration = record.segmentDurations[index]
                defer { start += segmentDuration }
                if record.segmentTexts[index] != nil { continue }
                guard await admitted() else { finish(.failure(.superseded)); return }
                let exportURL: URL
                // 接缝修复：非首段向前多带 1.5 秒重叠，拼接时按文本重叠去重，
                // 切点落在词中间也不丢字。计费时长仍按本段时长。
                let overlap = index == 0 ? 0.0 : min(1.5, start)
                do {
                    exportURL = try await exportSegment(audioURL: audioURL, start: start - overlap,
                                                        duration: segmentDuration + overlap)
                } catch {
                    // 定版只传 16k 单声道 WAV：导出失败即失败态重试，
                    // 不拿原格式直传（服务端按字节算秒，格式须一致）。
                    record.state = .failed
                    record.failureCode = "export"
                    guard await publish() else { finish(.failure(.persistenceFailed)); return }
                    finish(.failure(.exportFailed))
                    return
                }
                guard await admitted() else {
                    try? FileManager.default.removeItem(at: exportURL)
                    finish(.failure(.superseded))
                    return
                }
                let result: Result<String, Failure>
                if mode == .onDevice {
                    result = await recognizeOnDevice(
                        fileURL: exportURL, segmentDuration: segmentDuration + overlap)
                } else {
                    result = await uploadSegment(fileURL: exportURL,
                                                 durationSeconds: segmentDuration,
                                                 jobId: record.idempotencyKey,
                                                 chunkIndex: index,
                                                 chunkCount: record.segmentDurations.count,
                                                 accountId: accountId)
                }
                try? FileManager.default.removeItem(at: exportURL)
                guard await admitted() else { finish(.failure(.superseded)); return }
                switch result {
                case .success(let text):
                    record.segmentTexts[index] = text
                    guard await publish() else { finish(.failure(.persistenceFailed)); return }
                case .failure(let failure):
                    record.state = .failed
                    if failure == .expired {
                        // 换新 job 整段重来：旧分段文本与服务端缓存对不上，
                        // 下次点重试用新幂等键重新预扣转录。
                        record.idempotencyKey = UUID().uuidString
                        record.segmentTexts = Array(repeating: nil, count: record.segmentDurations.count)
                    }
                    record.failureCode = failure == .quotaExceeded ? "quota" : (failure == .tooLong ? "too_long" : (failure == .unauthorized ? "unauthorized" : "other"))
                    guard await publish() else { finish(.failure(.persistenceFailed)); return }
                    finish(.failure(failure))
                    return
                }
            }

            let replacement = joinSegments(record.segmentTexts.compactMap { $0 })
            if replacement.trimmed.isEmpty {
                record.state = .failed
                record.failureCode = "other"
                guard await publish() else { finish(.failure(.persistenceFailed)); return }
                finish(.failure(.other))
                return
            }
            record.transcriptText = replacement
            record.sourceHash = sourceHash
            record.state = .done
            record.failureCode = nil
            guard await publish() else { finish(.failure(.persistenceFailed)); return }
            finish(.success(record))
        }
    }

    // MARK: - 切分计划

    /// 60 秒/片（定版）：切点在整 60 秒 ±5 秒内找最安静的 0.5 秒窗
    /// （读不到电平时按整 60 秒切）；末片不足 60 秒照常一片。
    static func segmentPlan(audioURL: URL, durationSeconds: Double, targetSeconds: Double = 60) -> [Double] {
        guard durationSeconds > targetSeconds else { return [durationSeconds] }
        let rms = rmsWindows(audioURL: audioURL, windowSeconds: 0.5)
        var cuts: [Double] = [0]
        var target = targetSeconds
        while target < durationSeconds - 5 {
            var cut = target
            if let rms = rms {
                var bestValue = Float.greatestFiniteMagnitude
                var candidate = max((cuts.last ?? 0) + 30, target - 5)
                while candidate <= min(durationSeconds - 5, target + 5) {
                    let window = Int(candidate / 0.5)
                    if window >= 0, window < rms.count, rms[window] < bestValue {
                        bestValue = rms[window]
                        cut = candidate
                    }
                    candidate += 0.5
                }
            }
            cuts.append(cut)
            target = cut + targetSeconds
        }
        cuts.append(durationSeconds)
        var durations: [Double] = []
        for index in 1..<cuts.count {
            durations.append(cuts[index] - cuts[index - 1])
        }
        return durations.filter { $0 > 0 }
    }

    /// 接缝拼接：去首尾空白、剥情感标签、相邻段文本重叠去重、
    /// 接缝重复标点只留一个。
    static func joinSegments(_ segments: [String]) -> String {
        var result = ""
        for raw in segments {
            var text = raw.trimmed
            for tag in ["<|HAPPY|>", "<|SAD|>", "<|ANGRY|>", "<|NEUTRAL|>", "<|FEARFUL|>", "<|DISGUSTED|>", "<|SURPRISED|>", "<|EMO_UNKNOWN|>"] {
                text = text.replacingOccurrences(of: tag, with: "")
            }
            text = text.trimmed
            guard !text.isEmpty else { continue }
            if result.isEmpty { result = text; continue }
            // 重叠去重：result 尾与 text 头最长公共段（≥2 字）只留一份。
            var overlap = 0
            let maxOverlap = min(30, min(result.count, text.count))
            if maxOverlap >= 2 {
                for length in stride(from: maxOverlap, through: 2, by: -1) {
                    if result.suffix(length) == text.prefix(length) { overlap = length; break }
                }
            }
            var tail = String(text.dropFirst(overlap))
            // 接缝标点去重：两边同为句读时去掉后段首个。
            let punctuation: Set<Character> = ["。", "，", "、", "；", "：", "？", "！", ".", ",", "?", "!"]
            if let last = result.last, let first = tail.first,
               punctuation.contains(last), punctuation.contains(first) {
                tail = String(tail.dropFirst())
            }
            result += tail
        }
        return result
    }

    /// 端侧识别一段（SFSpeechRecognizer 强制 on-device，不联网、不计配额）。
    /// 截止口径：段时长＋60 秒封顶（段约 50 秒＋1.5 秒接缝重叠，
    /// 正常识别远快于实时，60 秒是模型加载与收尾余量）。识别器
    /// 不回终态（既无 final 也无 error）时超时取消任务并回
    /// onDeviceUnavailable，上层已有失败落盘／重试接管，inFlight
    /// 随 finish 清掉，不再永久卡「转录中」只能杀 App。
    private static func recognizeOnDevice(fileURL: URL,
                                          segmentDuration: Double) async -> Result<String, Failure> {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { return .failure(.onDeviceUnavailable) }
        // 候选顺序：现行语言映射优先（系统 en＋说中文时不先
        // 拿 en_US 硬识别出错误完成态），再系统区域，最后
        // zh_CN／en_US 兜底；逐个验端侧可用，全不可用才失败，
        // 不降级到不支持端侧的识别器（15-03）。
        let language = Locale.current.language.languageCode?.identifier ?? "zh"
        let mapped: String
        switch language {
        case "zh": mapped = "zh_CN"
        case "ja": mapped = "ja_JP"
        case "ko": mapped = "ko_KR"
        default: mapped = language
        }
        var seenIdentifiers = Set<String>()
        let candidates = [mapped, Locale.current.identifier, "zh_CN", "en_US"]
            .filter { seenIdentifiers.insert($0).inserted }
        var recognizer: SFSpeechRecognizer?
        for identifier in candidates {
            guard let candidate = SFSpeechRecognizer(
                    locale: Locale(identifier: identifier)),
                  candidate.isAvailable,
                  candidate.supportsOnDeviceRecognition else { continue }
            recognizer = candidate
            break
        }
        guard let recognizer = recognizer else {
            return .failure(.onDeviceUnavailable)
        }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        // 终态回调／超时／外层取消三路竞争同一盒子，锁内首个
        // 定局者 resume，其余丢弃：无锁 resumed 旗挡不住并发
        // 双回调的二次 resume，任务句柄保留才谈得上超时取消。
        let box = BearyResumeOnceBox<Result<String, Failure>>()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let error = error as NSError? {
                // SFSpeechRecognitionTask.error: only this domain/code means no speech.
                // Other errors must leave the segment nil so a retry can fill it.
                let noSpeech = error.domain == "kAFAssistantErrorDomain" && error.code == 1110
                box.resume(returning: noSpeech ? .success("") : .failure(.other))
            } else if let result, result.isFinal {
                box.resume(returning: .success(result.bestTranscription.formattedString))
            }
        }
        let deadline = max(segmentDuration, 0) + 60
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(deadline))
            guard !Task.isCancelled else { return }
            box.resumeBeforeCancellation(returning: .failure(.onDeviceUnavailable)) {
                task.cancel()
            }
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.attach(continuation)
            }
        } onCancel: {
            box.resumeBeforeCancellation(returning: .failure(.onDeviceUnavailable)) {
                task.cancel()
            }
        }
    }

    /// 逐 0.5 秒窗 RMS 电平（只读不改文件；失败返回 nil）。
    private static func rmsWindows(audioURL: URL, windowSeconds: Double) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: audioURL) else { return nil }
        let format = file.processingFormat
        let framesPerWindow = AVAudioFrameCount(format.sampleRate * windowSeconds)
        guard framesPerWindow > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesPerWindow) else { return nil }
        var windows: [Float] = []
        while file.framePosition < file.length {
            do {
                try file.read(into: buffer, frameCount: framesPerWindow)
            } catch {
                break
            }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            var sum: Float = 0
            let channelCount = Int(format.channelCount)
            for channel in 0..<channelCount {
                for frame in 0..<frames {
                    let sample = channels[channel][frame]
                    sum += sample * sample
                }
            }
            windows.append(sqrt(sum / Float(frames * max(1, channelCount))))
        }
        return windows.nilIfEmpty
    }

    // MARK: - 16k 单声道导出

    private enum ExportError: Error { case failed }

    /// 把 [start, start+duration) 导出为 16kHz 单声道 WAV（16bit PCM，定版）。
    /// 手写 WAV 头 + PCM 数据：字节数与秒数严格对应（服务端按字节算秒
    /// 预扣），不走 AVAssetWriter 的时间戳对齐（帧边界会留空隙/拒样本）。
    private static func exportSegment(audioURL: URL, start: Double, duration: Double) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let file = try AVAudioFile(forReading: audioURL)
            let inputFormat = file.processingFormat
            guard let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                   sampleRate: 16000, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                throw ExportError.failed
            }
            file.framePosition = AVAudioFramePosition(start * inputFormat.sampleRate)
            var remainingFrames = AVAudioFramePosition(duration * inputFormat.sampleRate)
            var pcm = Data()
            let chunkFrames: AVAudioFrameCount = 16384
            while remainingFrames > 0 {
                let framesToRead = AVAudioFrameCount(min(Int64(chunkFrames), remainingFrames))
                guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: framesToRead) else {
                    throw ExportError.failed
                }
                try file.read(into: inputBuffer, frameCount: framesToRead)
                if inputBuffer.frameLength == 0 { break }
                remainingFrames -= AVAudioFramePosition(inputBuffer.frameLength)
                let outputCapacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * 16000 / inputFormat.sampleRate) + 1024
                guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputCapacity) else {
                    throw ExportError.failed
                }
                var supplied = false
                var convertError: NSError?
                let status = converter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
                    if supplied {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    supplied = true
                    outStatus.pointee = .haveData
                    return inputBuffer
                }
                if status == .error { throw ExportError.failed }
                Self.appendPCM16(from: outputBuffer, to: &pcm)
            }
            // 冲刷转换器尾巴（重采样延迟样本）。
            if let tailBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096) {
                var convertError: NSError?
                _ = converter.convert(to: tailBuffer, error: &convertError) { _, outStatus in
                    outStatus.pointee = .endOfStream
                    return nil
                }
                Self.appendPCM16(from: tailBuffer, to: &pcm)
            }
            guard !pcm.isEmpty else { throw ExportError.failed }
            let outputURL = BearyPaths.temporary
                .appendingPathComponent("beary-transcript-\(UUID().uuidString).wav")
            try Self.wavData(pcm16: pcm).writeAtomically(to: outputURL)
            return outputURL
        }.value
    }

    private static func appendPCM16(from buffer: AVAudioPCMBuffer, to data: inout Data) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        for frame in 0..<Int(buffer.frameLength) {
            let clamped = max(-1, min(1, channel[frame]))
            var sample = Int16(clamped * Float(Int16.max)).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
    }

    /// 标准 44 字节 WAV 头（PCM、单声道、16kHz、16bit）。
    private static func wavData(pcm16: Data) -> Data {
        var data = Data()
        func appendString(_ string: String) { data.append(string.data(using: .ascii)!) }
        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        appendString("RIFF")
        appendUInt32(UInt32(36 + pcm16.count))
        appendString("WAVE")
        appendString("fmt ")
        appendUInt32(16)
        appendUInt16(1)
        appendUInt16(1)
        appendUInt32(16000)
        appendUInt32(32000)
        appendUInt16(2)
        appendUInt16(16)
        appendString("data")
        appendUInt32(UInt32(pcm16.count))
        data.append(pcm16)
        return data
    }

    // MARK: - 上传

    private struct TranscribeResponse: Decodable {
        var ok: Bool?
        var text: String?
        var transcript: String?
        var transcriptText: String?
        var quota: Quota?
        struct Quota: Decodable {
            var remainingSec: Double?
        }
        var error: String?
        var code: String?
    }

    private static func uploadSegment(fileURL: URL,
                                      durationSeconds: Double,
                                      jobId: String,
                                      chunkIndex: Int,
                                      chunkCount: Int,
                                      accountId: Int?) async -> Result<String, Failure> {
        // 幂等键 = job_id + chunk_index：失败重试同 job 同片，不重复扣。
        let idempotencyKey = "\(jobId)-chunk-\(chunkIndex)"
        guard let data = try? Data(contentsOf: fileURL) else { return .failure(.other) }
        let boundary = "beary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField("job_id", jobId)
        appendField("chunk_index", String(chunkIndex))
        appendField("chunk_count", String(chunkCount))
        appendField("duration_seconds", String(Int(durationSeconds.rounded())))
        appendField("idempotency_key", idempotencyKey)
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: BearyAPI.baseURL.appendingPathComponent("api/transcribe"))
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = body

        do {
            // 登录态走共享 cookie 存储（与 BearyAPI 同口径）。
            let (responseData, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let decoder = BearyJSON.decoder
            let decoded = try? decoder.decode(TranscribeResponse.self, from: responseData)
            if let remainingSec = decoded?.quota?.remainingSec {
                // 服务端按秒回剩余量；向下取整成分钟给预判，不假放行。
                BearyTranscriptQuota.storeRemainingMinutes(Int(max(0, remainingSec) / 60),
                                                           accountId: accountId)
            }
            if status == 401 || status == 403 {
                return .failure(.unauthorized)
            }
            let errorCode = (decoded?.error ?? decoded?.code ?? "").lowercased()
            // 429 不全是配额：服务端 rate_limited / daily_budget_exceeded /
            // upstream_rate_limited 也回 429，那些是稍后重试就能好的，
            // 只有 quota_exceeded（或 402）才算本月额度用完。
            if status == 402 || errorCode == "quota_exceeded" {
                return .failure(.quotaExceeded)
            }
            // 单片/请求体超限原样重传必然再 413，与单条超限同归
            // tooLong 禁用重试，不进可重试死路。
            if errorCode == "duration_too_long" || errorCode == "chunk_too_long"
                || errorCode == "request_too_large" {
                return .failure(.tooLong)
            }
            if status == 410 || errorCode == "result_expired" {
                return .failure(.expired)
            }
            guard (200..<300).contains(status), decoded?.ok != false,
                  let text = decoded?.text ?? decoded?.transcript ?? decoded?.transcriptText else {
                return .failure(.other)
            }
            return .success(text)
        } catch {
            return .failure(.other)
        }
    }
}

/// 转录入口行（编辑器与详情同款）：44pt 状态行 + 可展开区。
/// 调用方 configure 后行自理状态轮换；插入动作经 onInsert 交回调用方
/// （编辑器插光标处），返回 true 才记已插入。
/// 详情页 showsActions=false：只查看转写，不显插入／云端精修、不可编辑。
final class BearyTranscriptRowView: UIView, UITextViewDelegate {
    /// 是否显示插入／云端精修操作行（详情页关，只留查看）。
    var showsActions = true {
        didSet { if key != nil { refresh() } }
    }
    /// 插入回调：返回 true 表示已进正文（按钮变已插入、展开区不收起）。
    var onInsert: ((String) -> Bool)?
    /// 记录变更回调（落盘已由本行做；调用方同步草稿/Entry 镜像）。
    var onRecordChanged: ((BearyTranscriptRecord) -> Void)?
    /// Source verification is not a transcript write receipt. Let the
    /// composer independently flush its still-current draft when ready.
    var onAudioProofUpdated: (() -> Void)?
    /// 游客点入口：调用方走登录门（编辑器 toast、详情 onRequireLogin）。
    var onRequireLogin: (() -> Void)?

    private let rowButton = BearyHit44Button(type: .system)
    private let rowLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let chevronView = UIImageView()
    private let expandStack = UIStackView()
    private let actionRow = UIStackView()
    private let textView = UITextView()
    private let insertButton = BearyHit44Button(type: .system)
    private let refineLimit = UILabel()
    private let refineButton = BearyHit44Button(type: .system)

    private weak var presenter: UIViewController?
    private var key: String?
    private var audioURL: URL?
    private var durationSeconds: Double = 0
    private var accountId: Int?
    private var record = BearyTranscriptRecord()
    private var confirmedRecord = BearyTranscriptRecord()
    private var receipt: BearyTranscriptStore.Receipt?
    private var pendingText: String?
    private var pendingInserted = false
    private var seedAllowed = true
    private var bindingGeneration = 0
    private var operationGeneration = 0

    private struct Binding: Equatable {
        let key: String
        let accountId: Int?
        let url: URL
        let identity: BearyDraftImageStore.VideoFileFingerprint
        let authEpoch: Int
        let sessionGeneration: Int
        let clearEpoch: Int
        let purge: Int
        let editorClearTicket: BearyLocalClearDurableState.LocalMutationTicket?

        func isCurrent() -> Bool {
            (editorClearTicket.map { BearyLocalClearDurableState.acceptsLocalMutation($0) } ?? true)
                && accountId == BearyDraftStore.currentAccountId
                && authEpoch == SessionManager.shared.currentAuthEpoch
                && sessionGeneration == SessionManager.shared.currentSessionGeneration
                && clearEpoch == BearyCloudKitCheckpointStore.currentClearEpoch
                && purge == BearyEntrySync.shared.purgeGeneration(forAccountId: accountId ?? SessionManager.localAccountId)
                && BearyDraftImageStore.VideoFileFingerprint.read(url) == identity
        }
    }
    private var binding: Binding?
    private var verifiedAudioHash: String?
    private var verifyingAudio = false
    private var pendingSeed: (text: String, inserted: Bool, hash: String?)?
    private var sourceMismatch: Bool {
        guard let hash = verifiedAudioHash else { return true }
        if let expected = confirmedRecord.sourceHash { return expected != hash }
        if let previous = confirmedRecord.sourceFingerprint, let audioURL {
            return previous != BearyTranscriptStore.fingerprint(of: audioURL, durationSeconds: durationSeconds)
        }
        return false
    }
    private var expanded = false
    private var saveWorkItem: DispatchWorkItem?
    /// 同 key 在途转录的等待轮询（busy 时等它落盘再刷本行）。
    private var busyPollWorkItem: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        rowButton.translatesAutoresizingMaskIntoConstraints = false
        rowButton.addTarget(self, action: #selector(didTapRow), for: .touchUpInside)
        rowButton.bearyAddPressFeedback()
        rowLabel.translatesAutoresizingMaskIntoConstraints = false
        rowLabel.font = BearyDynamicType.secondaryFont()
        rowLabel.adjustsFontForContentSizeCategory = true
        rowLabel.textColor = BearyColors.ink
        // UI 审查二轮 A9：状态行允许换行长高，不再单行截尾。
        rowLabel.numberOfLines = 0
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = BearyColors.ink
        spinner.hidesWhenStopped = true
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.image = BearyIconImages.image(named: "icon_chevron_right", pointSize: 16)
        chevronView.tintColor = BearyColors.gray
        chevronView.contentMode = .scaleAspectFit

        let rowStack = UIStackView(arrangedSubviews: [rowLabel, spinner, UIView(), chevronView])
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.axis = .horizontal
        rowStack.spacing = BearySpace.sm
        rowStack.alignment = .center
        rowStack.isUserInteractionEnabled = false

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.font = BearyDynamicType.diaryBodyFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        // 转录正文行距走全 App 正文统一口径（字号×1.41）。
        let transcriptParagraph = NSMutableParagraphStyle()
        transcriptParagraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        textView.typingAttributes = [.font: BearyDynamicType.diaryBodyFont(), .foregroundColor: BearyColors.ink, .paragraphStyle: transcriptParagraph]
        textView.backgroundColor = BearyColors.surface2
        textView.layer.cornerRadius = BearyCorners.single
        textView.textContainerInset = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.sm, bottom: BearySpace.sm, right: BearySpace.sm)
        textView.delegate = self
        textView.accessibilityLabel = NSLocalizedString("transcript.text_accessibility", comment: "")

        insertButton.translatesAutoresizingMaskIntoConstraints = false
        insertButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        insertButton.setTitleColor(BearyColors.gray, for: .disabled)
        insertButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        insertButton.titleLabel?.adjustsFontForContentSizeCategory = true
        // UI 审查二轮 A9：竖向内边距让 intrinsic 随字号长（默认约 34＜44，视觉不变）。
        insertButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: 0, bottom: BearySpace.sm, right: 0)
        insertButton.addTarget(self, action: #selector(didTapInsert), for: .touchUpInside)
        insertButton.bearyAddPressFeedback()
        refineButton.translatesAutoresizingMaskIntoConstraints = false
        refineButton.setTitleColor(BearyColors.gray, for: .normal)
        refineButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        refineButton.titleLabel?.adjustsFontForContentSizeCategory = true
        refineButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: 0, bottom: BearySpace.sm, right: 0)
        refineButton.addTarget(self, action: #selector(didTapRefine), for: .touchUpInside)
        refineButton.bearyAddPressFeedback()

        expandStack.translatesAutoresizingMaskIntoConstraints = false
        expandStack.axis = .vertical
        expandStack.spacing = BearySpace.sm
        expandStack.alignment = .fill
        expandStack.isHidden = true
        expandStack.addArrangedSubview(textView)
        actionRow.addArrangedSubview(insertButton)
        actionRow.addArrangedSubview(UIView())
        actionRow.addArrangedSubview(refineButton)
        actionRow.axis = .horizontal
        actionRow.alignment = .center
        expandStack.addArrangedSubview(actionRow)
        refineLimit.font = BearyDynamicType.secondaryFont()
        refineLimit.adjustsFontForContentSizeCategory = true
        refineLimit.textColor = BearyColors.gray
        refineLimit.numberOfLines = 0
        expandStack.addArrangedSubview(refineLimit)

        let stack = UIStackView(arrangedSubviews: [rowButton, expandStack])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .fill
        addSubview(stack)
        rowButton.addSubview(rowStack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            // UI 审查二轮 A9：固定 44 改最小 44，上下留白约束逼行高随
            // 标签 intrinsic 长；默认行高约 18＋上下 sm 小于 44，视觉不变。
            rowButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            rowStack.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor),
            rowStack.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor),
            rowStack.topAnchor.constraint(greaterThanOrEqualTo: rowButton.topAnchor, constant: BearySpace.sm),
            rowStack.bottomAnchor.constraint(lessThanOrEqualTo: rowButton.bottomAnchor, constant: -BearySpace.sm),
            rowStack.centerYAnchor.constraint(equalTo: rowButton.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 16),
            chevronView.heightAnchor.constraint(equalToConstant: 16),
            textView.heightAnchor.constraint(equalToConstant: 132),
            insertButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            refineButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 配一段录音：key 为 voiceId（草稿）或 entryId（详情）；
    /// presenter 用于首次同意框。杀进程时转录中的记录在此自动续跑
    /// （同幂等键、只补未成功段，不重复扣）。
    func configure(key: String, audioURL: URL, durationSeconds: Double, accountId: Int?, presenter: UIViewController?,
                   editorClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = nil) {
        guard editorClearTicket.map({ BearyLocalClearDurableState.acceptsLocalMutation($0) }) ?? true,
              accountId == BearyDraftStore.currentAccountId,
              let identity = BearyDraftImageStore.VideoFileFingerprint.read(audioURL),
              BearyVoiceStore.sanitizedId(key) == key,
              let dir = BearyVoiceStore.readOnlyDirectory(forAccount: accountId),
              audioURL.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL,
              audioURL.deletingPathExtension().lastPathComponent == key else {
            clear()
            return
        }
        let next = Binding(key: key, accountId: accountId, url: audioURL, identity: identity,
            authEpoch: SessionManager.shared.currentAuthEpoch,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            clearEpoch: BearyCloudKitCheckpointStore.currentClearEpoch,
            purge: BearyEntrySync.shared.purgeGeneration(forAccountId: accountId ?? SessionManager.localAccountId),
            editorClearTicket: editorClearTicket)
        let same = binding == next
        if !same {
            flushPendingText()
            saveWorkItem?.cancel()
            busyPollWorkItem?.cancel()
            bindingGeneration &+= 1
            operationGeneration &+= 1
            pendingText = nil
            pendingInserted = false
            verifiedAudioHash = nil
            verifyingAudio = false
            pendingSeed = nil
            expanded = false
        }
        binding = next
        self.key = key
        self.audioURL = audioURL
        self.durationSeconds = durationSeconds
        self.accountId = accountId
        self.presenter = presenter
        let fingerprint = BearyTranscriptStore.fingerprint(of: audioURL, durationSeconds: durationSeconds)
        if !same || (pendingText == nil && !pendingInserted && !BearyTranscriptService.isInFlight(key: key)) {
            let snapshot = BearyTranscriptStore.snapshot(forKey: key, accountId: accountId)
            receipt = snapshot?.receipt
            let actual = snapshot?.record ?? BearyTranscriptRecord()
            confirmedRecord = actual
            var loaded = actual
            seedAllowed = snapshot != nil
            if let existing = loaded.sourceFingerprint, existing != fingerprint {
                // Different recording: never seed the former source's text.
                // Preserve the durable old text; it is not proof of the
                // changed recording and cannot be inserted or promoted.
                loaded.state = .failed
                loaded.failureCode = "other"
                seedAllowed = false
            }
            loaded.sourceFingerprint = fingerprint
            if loaded.failureCode == "unauthorized", !same, SessionManager.shared.isLoggedIn {
                loaded.failureCode = nil
            }
            record = loaded
        }
        isHidden = false
        refresh()
        if verifiedAudioHash == nil && !verifyingAudio {
            verifyingAudio = true
            let expectedBinding = bindingGeneration
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let digest = BearyDiaryAttachmentStore.fileHash(at: audioURL)
                DispatchQueue.main.async {
                    guard let self, self.bindingGeneration == expectedBinding,
                          self.binding == next, next.isCurrent() else { return }
                    self.verifyingAudio = false
                    self.verifiedAudioHash = digest
                    self.applyVerifiedAudio()
                    self.onAudioProofUpdated?()
                }
            }
        } else if verifiedAudioHash != nil {
            applyVerifiedAudio()
        }
    }

    private func applyVerifiedAudio() {
        guard let key, let binding, binding.isCurrent() else { return }
        if let pendingSeed, verifiedAudioHash != nil {
            self.pendingSeed = nil
            seedIfNeeded(transcriptText: pendingSeed.text, inserted: pendingSeed.inserted, sourceHash: pendingSeed.hash)
        }
        if BearyTranscriptService.isInFlight(key: key) { refresh(); return }
        if sourceMismatch || confirmedRecord.attemptSourceHash.map({ $0 != verifiedAudioHash }) == true {
            if record.state != .none || hasPriorText {
                record.state = .failed
                record.failureCode = "other"
            }
            refresh()
            return
        }
        if record.state == .transcribing, !BearyTranscriptService.isInFlight(key: key) {
            if hasPriorText {
                // A refinement of existing text is optional after interruption.
                // Keep the old text, never silently start another paid run.
                record.state = .failed
                record.failureCode = "other"
                refresh()
            } else if record.source != "cloud" || (SessionManager.shared.isLoggedIn
                       && BearyTranscriptConsent.hasConsented(accountId: accountId)
                       && (record.attemptSourceHash != nil || !record.segmentTexts.contains(where: { $0 != nil }))) {
                startTranscription(mode: record.source == "cloud" ? .cloud : .onDevice)
            } else {
                record.state = .failed
                record.failureCode = "other"
                refresh()
            }
        }
        refresh()
    }

    /// Seed only when the actual sidecar is known absent/empty for this
    /// recording, never overwrite a damaged or replaced source.
    func seedIfNeeded(transcriptText: String?, inserted: Bool, sourceHash: String? = nil) {
        guard let text = transcriptText, !text.isEmpty else { return }
        guard seedAllowed else {
            // Preserve the existing draft mirror, but unknown/corrupt
            // sidecar bytes never authorize overwriting that sidecar.
            pendingSeed = (text, inserted, sourceHash)
            return
        }
        guard record.state == .none else { return }
        guard let verifiedAudioHash, !verifyingAudio else {
            pendingSeed = (text, inserted, sourceHash)
            return
        }
        let knownHash = sourceHash.flatMap { BearyCloudKitSync.isContentHash($0) ? $0 : nil }
        var proposed = record
        proposed.sourceHash = knownHash
        proposed.transcriptText = text
        proposed.state = knownHash == nil || knownHash == verifiedAudioHash ? .done : .failed
        proposed.failureCode = proposed.state == .failed ? "other" : nil
        proposed.inserted = inserted
        if persist(proposed) { refresh() }
        else {
            pendingSeed = (text, inserted, sourceHash)
            showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
        }
    }

    func clear() {
        flushPendingText()
        saveWorkItem?.cancel()
        busyPollWorkItem?.cancel()
        bindingGeneration &+= 1
        operationGeneration &+= 1
        binding = nil
        verifiedAudioHash = nil
        verifyingAudio = false
        pendingSeed = nil
        receipt = nil
        pendingText = nil
        pendingInserted = false
        key = nil
        audioURL = nil
        expanded = false
        isHidden = true
    }

    var currentRecord: BearyTranscriptRecord { confirmedRecord }

    /// Ordinary draft saving is allowed before hashing has completed. A
    /// previously persisted draft mirror is not a new sidecar receipt and
    /// can be retained intact without pretending recognition completed.
    func snapshotForDraft() -> BearyTranscriptRecord? {
        guard let binding, binding.isCurrent(), flushPendingText() else { return nil }
        if let pendingSeed {
            var retained = BearyTranscriptRecord()
            retained.transcriptText = pendingSeed.text
            retained.inserted = pendingSeed.inserted
            retained.sourceHash = pendingSeed.hash
            retained.state = .done
            return retained
        }
        if let receipt,
           let actual = BearyTranscriptStore.snapshot(forKey: receipt.key, accountId: accountId),
           actual.receipt == receipt {
            return actual.record
        }
        // New recording need not wait for audio hashing, or lose its audio
        // because the transcript file cannot be read. Never synthesize its
        // text from an unknown sidecar; existing bytes stay untouched.
        return confirmedRecord.transcriptText == nil ? BearyTranscriptRecord() : nil
    }

    /// The official publication snapshot is strictly actual sidecar bytes,
    /// not the display's derived failure/source state or pending seed mirror.
    func snapshotForCommit(stopOperation: Bool = false) -> BearyTranscriptRecord? {
        if let pendingSeed, verifiedAudioHash != nil {
            self.pendingSeed = nil
            seedIfNeeded(transcriptText: pendingSeed.text, inserted: pendingSeed.inserted, sourceHash: pendingSeed.hash)
        }
        guard flushPendingText(), let binding, binding.isCurrent(),
              let receipt, let actual = BearyTranscriptStore.snapshot(forKey: receipt.key, accountId: accountId),
              actual.receipt == receipt, pendingSeed == nil else { return nil }
        if stopOperation {
            operationGeneration &+= 1
            busyPollWorkItem?.cancel()
        }
        // A verified digest is needed only to promote text; actual local
        // publication independently hashes the recording against sourceHash.
        return actual.record
    }

    private var hasPriorText: Bool { !(record.transcriptText ?? "").trimmed.isEmpty }

    private func acceptsOperation(bindingGeneration expectedBinding: Int, operation expectedOperation: Int,
                                  mode: BearyTranscriptService.Mode) -> Bool {
        guard bindingGeneration == expectedBinding, operationGeneration == expectedOperation,
              let binding, binding.isCurrent() else { return false }
        if mode == .cloud {
            return SessionManager.shared.isLoggedIn && binding.accountId != nil
                && BearyAPI.shared.authAccountId == binding.accountId
                && BearyTranscriptConsent.hasConsented(accountId: binding.accountId)
        }
        return true
    }

    // MARK: - 状态文案

    private var isPlus: Bool { BearyTranscriptQuota.isPlus() }
    private var billedMinutes: Int { BearyTranscriptQuota.billedMinutes(durationSeconds: durationSeconds) }
    private var singleLimit: Int { BearyTranscriptQuota.singleLimitMinutes(isPlus: isPlus) }
    private var isTooLong: Bool { durationSeconds > Double(singleLimit * 60) }
    private var canIdentifyCloudAccount: Bool {
        SessionManager.shared.isLoggedIn && accountId != nil && BearyAPI.shared.authAccountId == accountId
    }
    private var refineLimitMessage: String {
        String(format: NSLocalizedString(isPlus ? "transcript.too_long_plus" : "transcript.too_long_free", comment: ""), singleLimit)
    }
    private var isQuotaInsufficient: Bool {
        if record.failureCode == "quota" { return true }
        guard let remaining = BearyTranscriptQuota.knownRemainingMinutes(accountId: accountId) else { return false }
        return remaining < billedMinutes
    }

    private func refresh() {
        let text: String
        var chevronHidden = true
        var rowEnabled = true
        // 转写为空（没说话）：不显灰块；详情无操作行时整区无可展开，
        // 连 chevron 一起藏。编辑器仍留操作行，云端精修可再试一次。
        let hasText = !(record.transcriptText ?? "").trimmed.isEmpty
        let localRetry = record.state == .failed && record.source != "cloud"
        let cloudAction = !localRetry && !(record.source == "cloud" && record.state == .done) && canIdentifyCloudAccount
        let showLimit = cloudAction && isTooLong
        let canExpand = hasText || (showsActions && cloudAction)
        if record.state == .done {
            text = NSLocalizedString("transcript.done_view", comment: "")
            chevronHidden = !canExpand
            rowEnabled = canExpand
        } else if record.state == .transcribing {
            text = NSLocalizedString("transcript.transcribing", comment: "")
            rowEnabled = false
        } else if record.state == .failed {
            // A previous transcript is still readable, not proof that this retry finished.
            let priorTitle = localRetry ? "settings.privacy.transcript_title" : "transcript.done_view"
            text = NSLocalizedString(hasText ? priorTitle : "transcript.failed_retry", comment: "")
            chevronHidden = !hasText
        } else {
            // 默认端侧转录：不联网、不计配额，游客也能用。
            text = NSLocalizedString("transcript.convert_ondevice", comment: "")
        }
        rowLabel.text = text
        rowButton.accessibilityLabel = text
        rowButton.isEnabled = rowEnabled
        chevronView.isHidden = chevronHidden
        if record.state == .transcribing {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        textView.isHidden = !hasText
        textView.isEditable = showsActions && record.state != .transcribing && !sourceMismatch
        actionRow.isHidden = !showsActions
        expandStack.isHidden = !(expanded && (hasText || (record.state == .done && canExpand)))
        if (hasText || record.state == .done), textView.text != (pendingText ?? record.transcriptText ?? "") {
            textView.text = pendingText ?? record.transcriptText ?? ""
        }
        insertButton.setTitle(NSLocalizedString(record.inserted ? "transcript.inserted" : "transcript.insert", comment: ""), for: .normal)
        insertButton.isEnabled = !record.inserted && !pendingInserted && hasText && record.state != .transcribing && !sourceMismatch
        insertButton.accessibilityLabel = insertButton.title(for: .normal)
        refineButton.setTitle(NSLocalizedString(record.state == .failed ? "transcript.failed_retry" : "transcript.cloud_refine", comment: ""), for: .normal)
        refineButton.isHidden = !localRetry && (!cloudAction || showLimit)
        refineLimit.isHidden = !showsActions || !showLimit
        refineLimit.text = showLimit ? refineLimitMessage : nil
        refineButton.isEnabled = record.state != .transcribing && !verifyingAudio
        refineButton.accessibilityLabel = refineButton.title(for: .normal)
    }

    @discardableResult
    private func persist(_ proposed: BearyTranscriptRecord) -> Bool {
        guard let binding, binding.isCurrent(), let receipt else { return false }
        let save = {
            BearyTranscriptStore.saveChecked(proposed, expected: receipt,
                accountId: binding.accountId, authorized: { binding.isCurrent() })
        }
        let result: BearyTranscriptStore.Snapshot?
        if let editorClearTicket = binding.editorClearTicket {
            result = BearyLocalClearDurableState.withLocalMutation(editorClearTicket, save) ?? nil
        } else {
            result = save()
        }
        guard let saved = result, binding.isCurrent() else { return false }
        self.receipt = saved.receipt
        confirmedRecord = saved.record
        record = saved.record
        onRecordChanged?(saved.record)
        return true
    }

    @discardableResult
    private func flushPendingText() -> Bool {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard pendingText != nil || pendingInserted else { return true }
        var proposed = record
        if let pendingText { proposed.transcriptText = pendingText }
        if pendingInserted { proposed.inserted = true }
        guard persist(proposed) else {
            showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
            return false
        }
        pendingText = nil
        pendingInserted = false
        return true
    }

    // MARK: - 动作

    /// 录音弹窗「转成文字」胶囊的入口：飞卡落定后由编辑器调，
    /// 与点本行同口径（未转起转、失败重试、已转展开）。
    func beginTranscription() {
        didTapRow()
    }

    @objc private func didTapRow() {
        switch record.state {
        case .done:
            expanded.toggle()
            refresh()
        case .transcribing:
            showToast(NSLocalizedString("transcript.transcribing", comment: ""))
        case .failed where hasPriorText:
            expanded.toggle()
            refresh()
        case .none, .failed:
            if record.source == "cloud" { didTapRefine() }
            else { startTranscription(mode: .onDevice, userInitiated: true) }
        }
    }

    /// 云端精修：用户主动点才走云端（登录+同意+配额同旧口径），
    /// 结果替换端侧文本。
    @objc private func didTapRefine() {
        if record.state == .failed, record.source != "cloud" {
            startTranscription(mode: .onDevice, userInitiated: true)
            return
        }
        guard canIdentifyCloudAccount else {
            refresh()
            onRequireLogin?()
            return
        }
        guard !isTooLong else {
            showToast(refineLimitMessage)
            return
        }
        if BearyTranscriptConsent.hasConsented(accountId: accountId) {
            startCloudRefine()
        } else {
            presentConsent()
        }
    }

    private func startCloudRefine() {
        // Retry an existing cloud job, or explicitly start fresh refinement.
        // Keep the old confirmed text while assembling a different result.
        startTranscription(mode: .cloud, restart: !(record.source == "cloud" && record.state == .failed), userInitiated: true)
    }

    /// 首次同意框：独立一框说清录音离开设备发送转录、我们不留存；
    /// 同意才发起，取消不发起也不记同意。
    /// 行内提示：挂窗口根视图，编辑器与详情同款；无窗口时退回自身。
    private func showToast(_ message: String) {
        BearyToast.show(in: window ?? self, message: message)
    }

    /// 同意框宿主：优先 configure 传入的 presenter；它已释放或不在
    /// 窗口层级时现场取最顶层 VC，绝不静默 return 让点按没反应。
    private func consentPresenter() -> UIViewController? {
        if let presenter = presenter, presenter.view.window != nil {
            var top = presenter
            while let presented = top.presentedViewController { top = presented }
            return top
        }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    private func presentConsent() {
        guard let presenter = consentPresenter() else {
            showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
            return
        }
        // 站内居中弹窗：无「取消」钮，点弹窗外／读屏逃逸即取消，
        // 不发起也不记同意；同意钮才记同意并发起转录。
        let expectedBinding = bindingGeneration
        let expectedAccount = accountId
        BearyCenterDialog.show(
            from: presenter,
            title: NSLocalizedString("transcript.consent_title", comment: ""),
            message: NSLocalizedString("transcript.consent_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("transcript.consent_agree", comment: ""), style: .default) { [weak self] in
                    guard let self = self, self.bindingGeneration == expectedBinding,
                          self.accountId == expectedAccount, self.binding?.isCurrent() == true,
                          BearyAPI.shared.authAccountId == expectedAccount else { return }
                    BearyTranscriptConsent.setConsented(true, accountId: expectedAccount)
                    self.startCloudRefine()
                },
            ])
    }

    private func startTranscription(mode: BearyTranscriptService.Mode = .onDevice, restart: Bool = false, userInitiated: Bool = false) {
        guard flushPendingText(), let key, let audioURL, let binding, binding.isCurrent(),
              let verifiedAudioHash, !verifyingAudio, let receipt, BearyTranscriptStore.receiptIsCurrent(receipt, accountId: accountId) else {
            showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
            return
        }
        if BearyTranscriptService.isInFlight(key: key) {
            pollBusyTranscription(key: key)
            return
        }
        var initial = record
        let source = mode == .cloud ? "cloud" : "ondevice"
        let emptyCompleted = !initial.segmentTexts.isEmpty
            && initial.segmentTexts.allSatisfy { $0 != nil }
            && BearyTranscriptService.joinSegments(initial.segmentTexts.compactMap { $0 }).trimmed.isEmpty
        let changedSource = initial.attemptSourceHash.map { $0 != verifiedAudioHash }
            ?? initial.sourceHash.map { $0 != verifiedAudioHash } ?? false
        // Never turn a passive resume/poll into a new paid job after bytes
        // change or every segment completed empty. User must retry explicitly.
        if !userInitiated && (changedSource || emptyCompleted) {
            record = confirmedRecord
            record.state = .failed
            record.failureCode = "other"
            refresh()
            return
        }
        // Explicit retries of terminal empty or changed-source jobs restart;
        // interrupted same-source jobs still reuse confirmed segment receipts.
        if restart || (initial.source != nil && initial.source != source)
            || (userInitiated && emptyCompleted) || changedSource
            || (initial.attemptSourceHash == nil && initial.segmentTexts.contains(where: { $0 != nil })) {
            initial.segmentTexts = []
            initial.segmentDurations = []
            initial.idempotencyKey = UUID().uuidString
            initial.attemptSourceHash = verifiedAudioHash
        }
        initial.source = source
        initial.sourceFingerprint = BearyTranscriptStore.fingerprint(of: audioURL, durationSeconds: durationSeconds)
        initial.failureCode = nil
        operationGeneration &+= 1
        let expectedBinding = bindingGeneration
        let operation = operationGeneration
        guard acceptsOperation(bindingGeneration: expectedBinding, operation: operation, mode: mode) else {
            showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
            return
        }
        BearyTranscriptService.transcribe(key: key, audioURL: audioURL,
            durationSeconds: durationSeconds, accountId: accountId, mode: mode, initialRecord: initial,
            authorized: { [weak self] in
                self?.acceptsOperation(bindingGeneration: expectedBinding, operation: operation, mode: mode) == true
            }, onRecordChanged: { [weak self] updated in
                guard let self, self.acceptsOperation(bindingGeneration: expectedBinding,
                    operation: operation, mode: mode), self.persist(updated) else { return false }
                self.refresh()
                return true
            }, completion: { [weak self] result in
                guard let self, self.acceptsOperation(bindingGeneration: expectedBinding,
                    operation: operation, mode: mode) else { return }
                if case .failure(let failure) = result {
                    switch failure {
                    case .busy:
                        self.pollBusyTranscription(key: key)
                    case .persistenceFailed:
                        // Never announce a result which failed its write.
                        // Keep the last confirmed text and offer retry.
                        self.record = self.confirmedRecord
                        self.record.state = .failed
                        self.record.failureCode = "other"
                        self.showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
                    case .superseded:
                        self.record = self.confirmedRecord
                        self.record.state = .failed
                        self.record.failureCode = "other"
                        self.showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
                    case .exportFailed:
                        self.showToast(NSLocalizedString("transcript.export_failed_toast", comment: ""))
                    case .unauthorized:
                        if !self.showsActions {
                            self.showToast(NSLocalizedString("transcript.need_login", comment: ""))
                        }
                        self.onRequireLogin?()
                    case .onDeviceUnavailable:
                        self.showToast(NSLocalizedString("transcript.ondevice_unavailable_toast", comment: ""))
                    case .expired, .other:
                        self.showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
                    case .quotaExceeded, .tooLong:
                        break
                    }
                }
                self.refresh()
            })
    }

    /// 同 key 转录在途（另一处入口在跑）：等它结束读 sidecar 刷新，
    /// 不把本行卡在转录中、也不闪回失败。轮询上限约 5 分钟，
    /// 超时按失败收尾并提示（服务端单片租约 90 秒，不会更久）。
    private func pollBusyTranscription(key: String, attemptsLeft: Int = 150, restarted: Bool = false) {
        busyPollWorkItem?.cancel()
        let expectedBinding = bindingGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.key == key, self.bindingGeneration == expectedBinding,
                  self.binding?.isCurrent() == true else { return }
            if BearyTranscriptService.isInFlight(key: key), attemptsLeft > 0 {
                self.pollBusyTranscription(key: key, attemptsLeft: attemptsLeft - 1, restarted: restarted)
                return
            }
            if let snapshot = BearyTranscriptStore.snapshot(forKey: key, accountId: self.accountId) {
                self.record = snapshot.record
                self.confirmedRecord = snapshot.record
                self.receipt = snapshot.receipt
            }
            if self.record.state == .transcribing {
                if !self.hasPriorText, !restarted, !BearyTranscriptService.isInFlight(key: key) {
                    // 在途那路已结束却没落终态（被杀/异常）：本行续跑
                    // 一次（同意此前已过、幂等键不变），不直接判失败。
                    self.startTranscription(mode: self.record.source == "cloud" ? .cloud : .onDevice)
                    return
                }
                self.record.state = .failed
                self.record.failureCode = "other"
                self.showToast(NSLocalizedString("transcript.failed_toast", comment: ""))
            }
            self.refresh()
        }
        busyPollWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    @objc private func didTapInsert() {
        guard flushPendingText(), !record.inserted, !pendingInserted,
              !sourceMismatch, binding?.isCurrent() == true else { return }
        let text = textView.text.trimmed
        guard !text.isEmpty, onInsert?(text) == true else { return }
        pendingInserted = true
        _ = flushPendingText()
        refresh()
    }

    // MARK: - UITextViewDelegate（编辑转录文本，防抖落盘）

    func textViewDidChange(_ textView: UITextView) {
        guard showsActions, binding?.isCurrent() == true, record.state != .transcribing,
              !sourceMismatch else { return }
        pendingText = textView.text
        saveWorkItem?.cancel()
        let expectedBinding = bindingGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.bindingGeneration == expectedBinding else { return }
            _ = self.flushPendingText()
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        _ = flushPendingText()
    }
}
