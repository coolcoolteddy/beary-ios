import UIKit
import AVFoundation
import AVKit
import Darwin

// ===== 视频日记 App 端 =====
// 口径：只收 HEVC/H.264 的 mov/mp4；压缩路 720p H.264 mp4＋首帧封面，
// 原图路人人可用（2026-12-11 Li 定）；免费档单段 ≤60 秒且 ≤100MB、
// Plus 不限。编辑器选取与准备共用 BearyPlusGateLogic.videoAdmission。
// 媒体不走服务器：本地文件保存／发布时走 transport（片5 起无分片客户端）。

/// 视频日记处理失败：调用方按 case 给 toast（文案 key 见
/// composer.video.*，agent 拟、非 Li 定版）。
enum BearyVideoDiaryError: Error {
    /// 超过 60 秒。
    case tooLong
    /// 不是 HEVC/H.264 的 mov/mp4。
    case unsupportedFormat
    /// 无视频轨。
    case noVideoTrack
    /// 读不到源文件。
    case readFailed
    /// 压缩失败。
    case compressFailed
    /// 首帧封面取不到。
    case posterFailed
    /// 压缩产物落盘失败。
    case saveFailed
    /// 原图直通失败（无损拷源文件失败；调用方回落 720p 压缩路）。
    case prepareFailed
}

/// 视频日记压缩结果：压缩后的 mp4 文件（tmp 目录，调用方负责落盘或删掉）
/// ＋首帧封面 JPEG 数据＋时长与尺寸（上传 body 用）。
struct BearyCompressedVideo {
    let stamp: BearyDraftImageStore.VideoFileFingerprint

    func discardTemporaryFile() {
        stamp.discardIfCurrent(at: fileURL)
    }

    let fileURL: URL
    let duration: TimeInterval
    let width: Int
    let height: Int
    let posterData: Data
    let posterWidth: Int
    let posterHeight: Int
}

/// 视频原图直通结果：无损直通后的 mov/mp4 文件（tmp 目录，调用方负责落盘
/// 或删掉）＋首帧封面 JPEG 数据＋时长、尺寸与文件字节数（上传 body 用）。
struct BearyOriginalVideo {
    /// Picker-only identity, captured before the asynchronous handoff.
    let pickerStamp: BearyDraftImageStore.VideoFileFingerprint?

    let fileURL: URL
    let mimeType: String
    let fileExtension: String
    let fileSize: Int
    let duration: TimeInterval
    let width: Int
    let height: Int
    let posterData: Data
    let posterWidth: Int
    let posterHeight: Int
}

enum BearyVideoDiary {
    /// 免费档时长上限（与选取和保存共用）。
    static var maxDuration: TimeInterval { BearyPlusGate.freeVideoMaxDurationSeconds }
    /// 封面 JPEG 长边上限（仿图片缩略图尺寸口径放宽到 1280，见 PR 正文）。
    static let posterMaxSide: CGFloat = 1280
    /// 压缩等待上限：720p 重编码通常数秒内完成，超时按失败处理。
    static let exportTimeout: TimeInterval = 120
    /// 免费档大小上限（数值登记在 BearyPlusGate 限额表；检查在
    /// 保存/发布时，超了弹提示，不静默回落或压缩）。
    static var maxOriginalBytes: Int { BearyPlusGate.freeVideoMaxBytes }

    static func unlimitedVideo(accountId: Int) -> Bool {
        let user = SessionManager.shared.currentUser
        return (user?.id ?? SessionManager.localAccountId) == accountId && BearyPlusGate.canUsePlusFeature(user: user)
    }

    /// Bind the measurement to a regular file that stayed stable across AV loading.
    struct Measurement {
        let file: BearyDraftImageStore.VideoFileFingerprint
        let seconds: TimeInterval

        func admission(plus: Bool) -> BearyPlusGateLogic.VideoAdmission {
            BearyPlusGateLogic.videoAdmission(seconds: seconds, bytes: file.bytes, plus: plus)
        }
    }

    static func measure(_ url: URL) -> Measurement? {
        guard url.isFileURL, let file = BearyDraftImageStore.VideoFileFingerprint.read(url) else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let ready = DispatchSemaphore(value: 0)
        asset.loadValuesAsynchronously(forKeys: ["duration", "tracks"]) { ready.signal() }
        guard ready.wait(timeout: .now() + BearyLivePhoto.livePhotoLoadTimeout) == .success,
              asset.statusOfValue(forKey: "duration", error: nil) == .loaded,
              asset.statusOfValue(forKey: "tracks", error: nil) == .loaded,
              !asset.tracks(withMediaType: .video).isEmpty else { return nil }
        let seconds = CMTimeGetSeconds(asset.duration)
        guard seconds.isFinite, seconds > 0,
              BearyDraftImageStore.VideoFileFingerprint.read(url) == file else { return nil }
        return Measurement(file: file, seconds: seconds)
    }

    /// Capture before starting the asynchronous preparation.
    struct Origin {
        let account = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let generation = SessionManager.shared.currentSessionGeneration
        let epoch = SessionManager.shared.currentAuthEpoch
        let clear: BearyLocalClearDurableState.LocalMutationTicket?

        init(clear: BearyLocalClearDurableState.LocalMutationTicket?) { self.clear = clear }

        func current(for accountId: Int?) -> Bool {
            (accountId ?? SessionManager.localAccountId) == account && (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == account
                && generation == SessionManager.shared.currentSessionGeneration
                && epoch == SessionManager.shared.currentAuthEpoch
                && BearyLocalClearDurableState.acceptsLocalMutation(clear)
        }

        func allows(_ measured: Measurement, source: Measurement? = nil) -> Bool {
            let plus = unlimitedVideo(accountId: account)
            return measured.admission(plus: plus) == .allowed
                && (source == nil || source?.admission(plus: plus) == .allowed)
                && current(for: account)
        }
    }

    /// Hash off the main thread. The digest must cover the very inode that was
    /// measured, including size and both high-resolution change timestamps.
    struct BoundFile {
        let url: URL
        let stamp: BearyDraftImageStore.VideoFileFingerprint
        let hash: String

        static func read(_ url: URL, expecting stamp: BearyDraftImageStore.VideoFileFingerprint) -> Self? {
            guard BearyDraftImageStore.VideoFileFingerprint.read(url) == stamp,
                  let digest = BearyBackupPackage.sha256(fileURL: url), digest.bytes == stamp.bytes,
                  BearyDraftImageStore.VideoFileFingerprint.read(url) == stamp else { return nil }
            return Self(url: url, stamp: stamp, hash: digest.hex)
        }

        func current() -> Bool { BearyDraftImageStore.VideoFileFingerprint.read(url) == stamp }
    }

    /// An explicit size-reduction request authorizes reading the original
    /// oversized draft. Only the replacement must pass the output limits.
    final class CompressionInput {
        let origin: Origin
        let ticket: BearyDraftImageStore.VideoPairTicket
        let original: BoundFile
        let poster: BoundFile
        let copy: BoundFile

        func current() -> Bool {
            origin.current(for: origin.account) && original.current() && poster.current() && copy.current()
        }

        init?(ticket: BearyDraftImageStore.VideoPairTicket, origin: Origin) {
            func active() -> Bool { origin.current(for: origin.account) && ticket.isCurrent() }
            guard active(), let seconds = ticket.measuredSeconds, seconds.isFinite, seconds > 0,
                  let video = BoundFile.read(ticket.videoURL, expecting: ticket.video),
                  let cover = BoundFile.read(ticket.posterURL, expecting: ticket.poster), active(),
                  let staged = Self.snapshot(video, active: active) else { return nil }
            self.origin = origin
            self.ticket = ticket
            original = video
            poster = cover
            copy = staged
        }

        /// One open descriptor per inode. The temporary path is read-only
        /// from creation and never a hard link to a shared draft.
        private static func snapshot(_ source: BoundFile, active: () -> Bool) -> BoundFile? {
            let url = BearyPaths.temporary.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(source.url.pathExtension)
            let reader = open(source.url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard reader >= 0 else { return nil }
            let input = FileHandle(fileDescriptor: reader, closeOnDealloc: true)
            defer { try? input.close() }
            var from = stat()
            guard fstat(reader, &from) == 0, Int64(from.st_dev) == source.stamp.device,
                  UInt64(from.st_ino) == source.stamp.inode, active() else { return nil }
            let writer = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o400))
            guard writer >= 0 else { return nil }
            let output = FileHandle(fileDescriptor: writer, closeOnDealloc: true)
            var owned = stat()
            var keep = false
            defer {
                if !keep {
                    var current = stat()
                    if lstat(url.path, &current) == 0, current.st_dev == owned.st_dev, current.st_ino == owned.st_ino {
                        _ = unlink(url.path)
                    }
                }
                try? output.close()
            }
            guard fstat(writer, &owned) == 0 else { return nil }
            do {
                var remaining = source.stamp.bytes
                while remaining > 0 {
                    guard active(), let data = try input.read(upToCount: Int(min(remaining, 1024 * 1024))),
                          !data.isEmpty else { return nil }
                    try output.write(contentsOf: data)
                    remaining -= Int64(data.count)
                }
                try output.synchronize()
            } catch { return nil }
            guard active(), let stamp = BearyDraftImageStore.VideoFileFingerprint.read(url),
                  stamp.device == Int64(owned.st_dev), stamp.inode == UInt64(owned.st_ino),
                  stamp.bytes == source.stamp.bytes,
                  let file = BoundFile.read(url, expecting: stamp), file.hash == source.hash, active()
            else { return nil }
            keep = true
            return file
        }

        deinit {
            copy.stamp.discardIfCurrent(at: copy.url)
        }
    }

    enum CompressionSource {
        case picked(Measurement, Origin)
        case existing(CompressionInput)
    }

    /// Only the disposable prepared file is moved. No previous draft media is
    /// retired until the installed pair matches both digests and the live scope.
    static func savePreparedPick(url: URL, posterData: Data, ext: String, scope: BearyVideoPickScope,
                                 clearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
                                 origin: Origin, source: Measurement?,
                                 compression: CompressionInput? = nil,
                                 expectedOutput: BearyDraftImageStore.VideoFileFingerprint)
        -> (videoFile: String, posterFile: String, lease: BearyDraftMediaLeaseRegistry.Lease,
            ticket: BearyDraftImageStore.VideoPairTicket)? {
        guard (source != nil) != (compression != nil),
              clearTicket == origin.clear, origin.current(for: scope.ownerAccountId), origin.epoch == scope.authEpoch,
              compression?.current() != false,
              let measured = measure(url), measured.file == expectedOutput,
              origin.allows(measured, source: source),
              let seconds = Int(exactly: measured.seconds.rounded()),
              let video = BoundFile.read(url, expecting: measured.file),
              let saved = BearyDraftImageStore.saveDiaryVideoOriginalFile(
                sourceURL: url, posterData: posterData, fileExtension: ext,
                forAccount: scope.ownerAccountId, clearTicket: origin.clear,
                admitted: {
                    video.current() && compression?.current() != false && origin.allows(measured, source: source)
                }) else { return nil }
        guard let ticket = BearyDraftImageStore.validatedVideoIntent(BearyDraftVideoItem(
            localFile: saved.videoFile, posterFile: saved.posterFile, duration: seconds),
            accountId: scope.ownerAccountId).ticket,
              ticket.video == saved.video, ticket.poster == saved.poster,
              let installedSeconds = ticket.measuredSeconds,
              BoundFile.read(ticket.videoURL, expecting: saved.video)?.hash == video.hash,
              BoundFile.read(ticket.posterURL, expecting: saved.poster)?.hash == BearyCrypto.sha256Hex(posterData),
              ticket.isCurrent(), origin.allows(Measurement(file: ticket.video, seconds: installedSeconds), source: source),
              compression?.current() != false, origin.allows(measured, source: source) else {
            _ = BearyLocalClearDurableState.withLocalMutation(origin.clear) {
                saved.discard()
            }
            return nil
        }
        return (saved.videoFile, saved.posterFile, saved.lease, ticket)
    }

    /// 时长文案：m:ss（角标与编辑器视频行共用）。
    static func formattedDuration(_ seconds: TimeInterval) -> String {
        // N115：非有限/非正/超 24 小时按无时长（空串，角标藏）。
        guard seconds.isFinite, seconds > 0, seconds <= 24 * 60 * 60 else { return "" }
        let total = Int(seconds.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    /// 源文件时长（秒）：读不出或无视频轨时返回对应错误。
    /// 回调在主线程。
    static func duration(of url: URL, completion: @escaping (Result<TimeInterval, BearyVideoDiaryError>) -> Void) {
        guard url.isFileURL else {
            DispatchQueue.main.async { completion(.failure(.readFailed)) }
            return
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        asset.loadValuesAsynchronously(forKeys: ["duration", "tracks"]) {
            var loadError: NSError?
            guard asset.statusOfValue(forKey: "duration", error: &loadError) == .loaded,
                  asset.statusOfValue(forKey: "tracks", error: &loadError) == .loaded else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            guard !asset.tracks(withMediaType: .video).isEmpty else {
                DispatchQueue.main.async { completion(.failure(.noVideoTrack)) }
                return
            }
            let seconds = CMTimeGetSeconds(asset.duration)
            guard seconds.isFinite, seconds > 0 else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            DispatchQueue.main.async { completion(.success(seconds)) }
        }
    }

    /// 压缩＋封面：源 mov/mp4 → 720p H.264 mp4（AVAssetExportPreset1280x720，
    /// 长宽比保持在 720p 界内）＋ 0 秒帧封面 JPEG。
    /// 位置元数据随压缩剥掉（只留非位置项，与 BearyLivePhoto
    /// videoDataByStrippingLocation 同口径；重编码本身不带 GPS 轨，
    /// 这里再把文件级位置项过滤掉，不把经纬度发上服务端）。
    /// 非 HEVC/H.264／无视频轨时直接失败，不静默截断或转码（时长不在这里拦，
    /// 免费档统一规则在保存时检查）。
    /// 回调在主线程；成功时 fileURL 在 tmp 目录，调用方须尽快落盘。
    static func compressVideo(sourceURL: URL, completion: @escaping (Result<BearyCompressedVideo, BearyVideoDiaryError>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let asset = AVURLAsset(url: sourceURL)
            let loadSemaphore = DispatchSemaphore(value: 0)
            asset.loadValuesAsynchronously(forKeys: ["duration", "tracks", "metadata"]) {
                loadSemaphore.signal()
            }
            guard loadSemaphore.wait(timeout: .now() + BearyLivePhoto.livePhotoLoadTimeout) == .success else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            var loadError: NSError?
            guard asset.statusOfValue(forKey: "duration", error: &loadError) == .loaded,
                  asset.statusOfValue(forKey: "tracks", error: &loadError) == .loaded else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            let seconds = CMTimeGetSeconds(asset.duration)
            guard seconds.isFinite, seconds > 0 else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            guard let videoTrack = asset.tracks(withMediaType: .video).first else {
                DispatchQueue.main.async { completion(.failure(.noVideoTrack)) }
                return
            }
            guard isSupportedCodec(track: videoTrack) else {
                DispatchQueue.main.async { completion(.failure(.unsupportedFormat)) }
                return
            }
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
                DispatchQueue.main.async { completion(.failure(.compressFailed)) }
                return
            }
            let outputURL = BearyPaths.temporary
                .appendingPathComponent("beary-video-\(UUID().uuidString).mp4")
            session.outputURL = outputURL
            session.outputFileType = .mp4
            // 剥位置元数据：只留非位置项（见 isLocationMetadataItem）。
            if asset.statusOfValue(forKey: "metadata", error: &loadError) == .loaded {
                session.metadata = asset.metadata.filter { !isLocationMetadataItem($0) }
            }
            let exportSemaphore = DispatchSemaphore(value: 0)
            session.exportAsynchronously {
                exportSemaphore.signal()
            }
            guard exportSemaphore.wait(timeout: .now() + exportTimeout) == .success,
                  session.status == .completed else {
                session.cancelExport()
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.compressFailed)) }
                return
            }
            guard let size = videoDisplaySize(track: videoTrack), size.width > 0, size.height > 0,
                  FileManager.default.fileExists(atPath: outputURL.path) else {
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.compressFailed)) }
                return
            }
            let outputStamp = BearyDraftImageStore.VideoFileFingerprint.read(outputURL)
            guard let stamp = outputStamp, let poster = posterImageData(for: outputURL),
                  BearyDraftImageStore.VideoFileFingerprint.read(outputURL) == stamp else {
                outputStamp?.discardIfCurrent(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.posterFailed)) }
                return
            }
            let result = BearyCompressedVideo(
                stamp: stamp, fileURL: outputURL, duration: seconds,
                width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                posterData: poster.data, posterWidth: poster.w, posterHeight: poster.h)
            DispatchQueue.main.async { completion(.success(result)) }
        }
    }

    /// 原图直通＋封面：源 mov/mp4 → 无损直通（AVAssetExportPresetPassthrough，
    /// 只重封装、不重编码，HEVC 的杜比视界／HLG 增益信息原样保留）＋ 0 秒帧
    /// 封面 JPEG。位置元数据用 compressVideo 同款过滤（只留非位置项）；
    /// 时长／编码校验与 compressVideo 同款口径，非 HEVC/H.264／无视频轨直接
    /// 失败，不静默截断或转码（时长不在这里拦，免费档统一规则在保存时检查）；
    /// 直通本身失败返回 .prepareFailed，调用方回落 720p。回调在主线程；成功时 fileURL 在 tmp 目录，调用方
    /// 须尽快落盘。
    static func prepareOriginal(sourceURL: URL, completion: @escaping (Result<BearyOriginalVideo, BearyVideoDiaryError>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let asset = AVURLAsset(url: sourceURL)
            let loadSemaphore = DispatchSemaphore(value: 0)
            asset.loadValuesAsynchronously(forKeys: ["duration", "tracks", "metadata"]) {
                loadSemaphore.signal()
            }
            guard loadSemaphore.wait(timeout: .now() + BearyLivePhoto.livePhotoLoadTimeout) == .success else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            var loadError: NSError?
            guard asset.statusOfValue(forKey: "duration", error: &loadError) == .loaded,
                  asset.statusOfValue(forKey: "tracks", error: &loadError) == .loaded else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            let seconds = CMTimeGetSeconds(asset.duration)
            guard seconds.isFinite, seconds > 0 else {
                DispatchQueue.main.async { completion(.failure(.readFailed)) }
                return
            }
            guard let videoTrack = asset.tracks(withMediaType: .video).first else {
                DispatchQueue.main.async { completion(.failure(.noVideoTrack)) }
                return
            }
            guard isSupportedCodec(track: videoTrack) else {
                DispatchQueue.main.async { completion(.failure(.unsupportedFormat)) }
                return
            }
            guard let size = videoDisplaySize(track: videoTrack), size.width > 0, size.height > 0 else {
                DispatchQueue.main.async { completion(.failure(.prepareFailed)) }
                return
            }
            // 直通输出类型跟源文件走（.mov → .mov，.mp4 → .mp4），扩展名与
            // 上传 mime（video/quicktime / video/mp4）保持一致。
            let ext = sourceURL.pathExtension.lowercased() == "mp4" ? "mp4" : "mov"
            let outputType: AVFileType = ext == "mp4" ? .mp4 : .mov
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
                DispatchQueue.main.async { completion(.failure(.prepareFailed)) }
                return
            }
            let outputURL = BearyPaths.temporary
                .appendingPathComponent("beary-video-orig-\(UUID().uuidString).\(ext)")
            session.outputURL = outputURL
            session.outputFileType = outputType
            // 剥位置元数据：只留非位置项（见 isLocationMetadataItem）。
            if asset.statusOfValue(forKey: "metadata", error: &loadError) == .loaded {
                session.metadata = asset.metadata.filter { !isLocationMetadataItem($0) }
            }
            let exportSemaphore = DispatchSemaphore(value: 0)
            session.exportAsynchronously {
                exportSemaphore.signal()
            }
            guard exportSemaphore.wait(timeout: .now() + exportTimeout) == .success,
                  session.status == .completed,
                  FileManager.default.fileExists(atPath: outputURL.path) else {
                session.cancelExport()
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.prepareFailed)) }
                return
            }
            guard let fileSize = FileManager.default.fileSize(at: outputURL).map(Int.init), fileSize > 0 else {
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.prepareFailed)) }
                return
            }
            let pickerStamp = BearyDraftImageStore.VideoFileFingerprint.read(outputURL)
            guard let poster = posterImageData(for: outputURL) else {
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.posterFailed)) }
                return
            }
            let result = BearyOriginalVideo(
                pickerStamp: pickerStamp,
                fileURL: outputURL, mimeType: ext == "mp4" ? "video/mp4" : "video/quicktime",
                fileExtension: ext, fileSize: fileSize, duration: seconds,
                width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                posterData: poster.data, posterWidth: poster.w, posterHeight: poster.h)
            DispatchQueue.main.async { completion(.success(result)) }
        }
    }

    /// 只收 HEVC/H.264：视频轨任一格式描述为 hvc1/hev1/avc1 即接受，
    /// 其余编码（VP9/ProRes 等）拒收，不静默转码。
    private static func isSupportedCodec(track: AVAssetTrack) -> Bool {
        for description in track.formatDescriptions {
            guard CFGetTypeID(description as CFTypeRef) == CMFormatDescriptionGetTypeID()
            else { continue }
            let desc = description as! CMFormatDescription
            let subtype = CMFormatDescriptionGetMediaSubType(desc)
            if subtype == kCMVideoCodecType_HEVC || subtype == kCMVideoCodecType_H264 {
                return true
            }
        }
        return false
    }

    /// 视频显示尺寸：naturalSize 经 preferredTransform 校正方向
    /// （竖拍 naturalSize 是横的，须按 transform 换向）。
    private static func videoDisplaySize(track: AVAssetTrack) -> CGSize? {
        let size = track.naturalSize
        guard size.width > 0, size.height > 0 else { return nil }
        let transform = track.preferredTransform
        let swapped = abs(transform.b) == 1 && abs(transform.c) == 1
        return swapped ? CGSize(width: size.height, height: size.width) : size
    }

    /// 首帧封面：0 秒帧 → JPEG（长边不超过 posterMaxSide，与
    /// BearyImagePrep.jpegData 同款编码口径）。
    private static func posterImageData(for fileURL: URL) -> (data: Data, w: Int, h: Int)? {
        let asset = AVURLAsset(url: fileURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var actualTime = CMTime.zero
        guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: &actualTime) else {
            return nil
        }
        let image = UIImage(cgImage: cgImage)
        return BearyImagePrep.jpegData(image, maxSide: posterMaxSide, quality: 0.85)
    }

    /// 位置元数据判定（与 BearyLivePhoto.isLocationMetadataItem 同口径，
    /// 该函数是私有的，这里复述一份）：文件级 QuickTime 位置项
    /// （ISO6709）与通用 location 键、旧式 udta ©xyz；其余元数据原样保留。
    private static func isLocationMetadataItem(_ item: AVMetadataItem) -> Bool {
        if let identifier = item.identifier?.rawValue,
           identifier == AVMetadataIdentifier.quickTimeMetadataLocationISO6709.rawValue {
            return true
        }
        if item.commonKey == .commonKeyLocation {
            return true
        }
        if let key = item.key as? String {
            if key == "©xyz" || key.lowercased().contains("location") {
                return true
            }
        }
        return false
    }
}

/// Read an already-available local video. No registration or download is
/// initiated here; the caller must already have permission to display its key.
func bearyLocalVideoURL(videoKey: String, accountId: Int?) -> URL? {
    BearyOwnMediaStore.videoFileURL(videoKey: videoKey, accountId: accountId)
        ?? BearyCloudKitSync.localMediaFileURL(forKey: videoKey)
}

/// 视频区共用渲染（时间线／卡片／详情三处同一口径，防再漏一处）：
/// 上锁未揭示整区藏；本地字节（本人持久库／内容哈希媒体）优先播本地，
/// 无本地才走签名链接并后台落盘；签名过期回调调用方重拉条目续播。
/// 无 videoKey 或无本地字节且无签名链接时整区隐藏、不占位。
func bearyRenderVideo(entry: Entry, into view: BearyVideoPlayerView,
                      onSignedURLExpired: ((String) -> Void)?) {
    if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
        view.clear()
        return
    }
    let account = BearyImageLoader.shared.currentAccountId
    guard let videoKey = BearyVideoPlayerView.candidateKey(entry) else {
        // Image-only timeline cells also entered the old shared register.
        BearyOwnMediaStore.registerForRendering(entry: entry, accountId: account)
        view.clear()
        return
    }
    let duration = entry.videoDuration.map { TimeInterval($0) }
    let posterSize = bearyPosterSize(entry: entry)
    let token = view.beginPendingRender(duration: duration, posterSize: posterSize)
    BearyOwnMediaStore.registerForRendering(entry: entry, accountId: account) { [weak view] receipt in
        guard let receipt, BearyOwnMediaStore.receiptCurrent(receipt) else {
            DispatchQueue.main.async { [weak view] in view?.rejectPendingRender(token) }
            return
        }
        let local = bearyLocalVideoURL(videoKey: videoKey, accountId: account)
        let remote = local == nil ? BearyImageURLs.allowedMediaURL(entry.videoUrl) : nil
        let posterURL: URL?
        if local == nil, let remotePoster = BearyImageURLs.allowedMediaURL(entry.videoPosterUrl) {
            posterURL = remotePoster
        } else {
            posterURL = entry.videoPosterKey.flatMap { BearyImageURLs.imageURL(key: $0, thumb: false) }
        }
        DispatchQueue.main.async { [weak view] in
            guard let view, BearyOwnMediaStore.receiptCurrent(receipt),
                  !BearyDiaryLock.isLockedUnrevealed(entry: entry),
                  let url = local ?? remote else {
                view?.rejectPendingRender(token)
                return
            }
            let expiry: (() -> Void)? = remote != nil ? {
                guard let entryId = entry.id, !entryId.isEmpty else { return }
                onSignedURLExpired?(entryId)
            } : nil
            if view.finishPendingRender(token, posterURL: posterURL, videoURL: url,
                                        duration: duration, posterSize: posterSize, expiry: expiry),
               let remote {
                BearyOwnMediaStore.persistVideoFromRendering(videoKey: videoKey, remoteURL: remote,
                                                             accountId: account, receipt: receipt)
            }
        }
    }
}

/// 入库封面宽高（imgDims 以封面 key 索引）：首帧定封面容器比用；无记录回 nil 走 16:9。
func bearyPosterSize(entry: Entry) -> CGSize? {
    guard let key = entry.videoPosterKey, let dims = entry.imgDims?[key],
          dims.count >= 2, dims[0] > 0, dims[1] > 0 else { return nil }
    return CGSize(width: dims[0], height: dims[1])
}

final class BearyVideoPlayerView: UIView {
    private let posterImageView = UIImageView()
    /// 共享转场只飞封面：对外只暴露封面图层（播放钮／角标不飞）。
    var heroPosterImageView: UIImageView { posterImageView }
    private let playButton = UIButton(type: .system)
    private let durationBadge = UIView()
    private let durationLabel = UILabel()
    private var aspectConstraint: NSLayoutConstraint?
    private var videoURL: URL?
    private var pendingRender: UUID?
    private var pendingPlay = false

    /// Reserve the original aspect ratio, but do not expose a remote URL
    /// until the worker has checked the durable local registry first.
    func beginPendingRender(duration: TimeInterval?, posterSize: CGSize?) -> UUID {
        configure(posterURL: nil, videoURL: nil, duration: duration, posterSize: posterSize)
        onSignedURLExpired = nil
        let token = UUID()
        pendingRender = token
        pendingPlay = false
        return token
    }

    func rejectPendingRender(_ token: UUID) {
        guard pendingRender == token else { return }
        clear()
    }

    @discardableResult
    func finishPendingRender(_ token: UUID, posterURL: URL?, videoURL: URL,
                             duration: TimeInterval?, posterSize: CGSize?, expiry: (() -> Void)?) -> Bool {
        guard pendingRender == token else { return false }
        let autoplay = pendingPlay
        configure(posterURL: posterURL, videoURL: videoURL, duration: duration, posterSize: posterSize)
        onSignedURLExpired = expiry
        if autoplay { playNow() }
        return true
    }
    /// 本地化批4支17：签名链接失效（播放失败）时回调调用方重拉条目
    /// 只刷新签名；本地文件播放失败不回调。只回调一次，防失败循环。
    var onSignedURLExpired: (() -> Void)?
    /// 点按播放前守卫（时间线多选态只点选不播放，与图片条同口径）；
    /// nil 即放行（卡片／详情）。
    var shouldPlay: (() -> Bool)?
    private var signedRefreshAttempted = false
    private var itemStatusObservation: NSKeyValueObservation?
    private var player: AVPlayer?
    private weak var presentedPlayerVC: AVPlayerViewController?

    /// 封面加载后回调（长宽比首帧已定版、不随封面到达改高，调用方一般不用管）。
    var onPosterLoaded: ((UIImage) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        layer.cornerRadius = BearyCorners.single
        backgroundColor = BearyColors.surface2
        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.clipsToBounds = true
        posterImageView.isAccessibilityElement = false
        posterImageView.accessibilityIgnoresInvertColors = true
        addSubview(posterImageView)
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.setImage(UIImage(named: "icon_play"), for: .normal)
        playButton.tintColor = .white
        playButton.backgroundColor = UIColor(white: 0, alpha: 0.55)
        playButton.layer.cornerRadius = (BearySpace.xxxl + BearySpace.md) / 2
        playButton.clipsToBounds = true
        playButton.accessibilityLabel = NSLocalizedString("video_diary.play", comment: "")
        playButton.addTarget(self, action: #selector(didTapPlay), for: .touchUpInside)
        addSubview(playButton)
        durationBadge.translatesAutoresizingMaskIntoConstraints = false
        durationBadge.backgroundColor = UIColor(white: 0, alpha: 0.55)
        durationBadge.clipsToBounds = true
        durationBadge.isHidden = true
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.font = BearyDynamicType.captionFont()
        durationLabel.adjustsFontForContentSizeCategory = true
        durationLabel.textColor = .white
        durationLabel.isAccessibilityElement = false
        durationBadge.addSubview(durationLabel)
        addSubview(durationBadge)
        let playSize = BearySpace.xxxl + BearySpace.md
        NSLayoutConstraint.activate([
            posterImageView.topAnchor.constraint(equalTo: topAnchor),
            posterImageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            posterImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            posterImageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            playButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: playSize),
            playButton.heightAnchor.constraint(equalToConstant: playSize),
            durationBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.sm),
            durationBadge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.sm),
            durationLabel.topAnchor.constraint(equalTo: durationBadge.topAnchor, constant: BearySpace.xs),
            durationLabel.bottomAnchor.constraint(equalTo: durationBadge.bottomAnchor, constant: -BearySpace.xs),
            durationLabel.leadingAnchor.constraint(equalTo: durationBadge.leadingAnchor, constant: BearySpace.sm),
            durationLabel.trailingAnchor.constraint(equalTo: durationBadge.trailingAnchor, constant: -BearySpace.sm),
        ])
        setAspectRatio(BearyVideoPlayerView.defaultAspectRatio)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = NSLocalizedString("video_diary.play", comment: "")
        // 默认隐藏：调用方 configure 时才显现；卡片复用／无视频时不占位。
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 默认长宽比 16:9（封面图到之前先用它占位，见任务口径）。
    static let defaultAspectRatio: CGFloat = 16.0 / 9.0

    static func candidateKey(_ entry: Entry) -> String? {
        guard let key = entry.videoKey, !key.isEmpty else { return nil }
        return key
    }

    static func posterAspect(_ size: CGSize?) -> CGFloat {
        guard let size, size.width > 0, size.height > 0 else { return defaultAspectRatio }
        return min(defaultAspectRatio, max(3.0 / 4.0, size.width / size.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        durationBadge.layer.cornerRadius = durationBadge.bounds.height / 2
    }

    /// 封面容器长宽比首帧定版：有入库宽高（imgDims 封面项）按其夹取后定版，
    /// 无宽高恒 16:9；封面图到达后不再改比，避免高度二次变化顶走下方内容
    /// （布局跳动批 7）。竖版封面在容器内 aspectFill 裁切，播放仍是完整画面。
    private func setAspectRatio(_ ratio: CGFloat) {
        guard ratio > 0 else { return }
        aspectConstraint?.isActive = false
        let constraint = heightAnchor.constraint(equalTo: widthAnchor, multiplier: 1 / ratio)
        constraint.priority = UILayoutPriority(999)
        constraint.isActive = true
        aspectConstraint = constraint
    }

    /// 配视频：posterURL 缺失时只留底色＋播放钮，不亮失败态；
    /// videoURL 缺失时整区由调用方隐藏（本视图不自行决定显隐）。
    func configure(posterURL: URL?, videoURL: URL?, duration: TimeInterval?, posterSize: CGSize? = nil) {
        pendingRender = nil
        pendingPlay = false
        stopPlayback()
        signedRefreshAttempted = false
        self.videoURL = videoURL
        isHidden = false
        if let duration = duration, !BearyVideoDiary.formattedDuration(duration).isEmpty {
            durationLabel.text = BearyVideoDiary.formattedDuration(duration)
            durationBadge.isHidden = false
            accessibilityValue = BearyVideoDiary.formattedDuration(duration)
        } else {
            durationBadge.isHidden = true
            accessibilityValue = nil
        }
        // 首帧定版：入库宽高夹在 [3:4, 16:9] 内（极端竖图不把卡撑爆），
        // 无宽高用默认 16:9；封面到达只换图、不改高。
        setAspectRatio(Self.posterAspect(posterSize))
        posterImageView.bearySetImage(url: posterURL, placeholder: nil, onSuccess: { [weak self] image in
            guard let self = self, image.size.width > 0, image.size.height > 0 else { return }
            self.onPosterLoaded?(image)
        })
    }

    /// 签名刷新后自动续播（调用方重拉条目、重新 configure 后调）。
    func playNow() { didTapPlay() }

    override func accessibilityActivate() -> Bool {
        guard videoURL != nil || pendingRender != nil, shouldPlay?() ?? true else { return false }
        didTapPlay()
        return true
    }

    /// 无扩展名的内容寻址视频沿用 Composer 的 MIME 覆盖。保留旧参数标签，
    /// 所有调用都只读原 URL，避免临时硬链接延长文件寿命或串用同名视频。
    static func playableAsset(for url: URL, allowTemporaryLink _: Bool = false) -> AVURLAsset {
        guard url.isFileURL, url.pathExtension.isEmpty else {
            return AVURLAsset(url: url)
        }
        var isQuickTime = false
        if let handle = try? FileHandle(forReadingFrom: url) {
            let head = (try? handle.read(upToCount: 12)) ?? Data()
            try? handle.close()
            if head.count >= 12, head[4..<8] == Data("ftyp".utf8) {
                isQuickTime = head[8..<12] == Data("qt  ".utf8)
            }
        }
        let mime = isQuickTime ? "video/quicktime" : "video/mp4"
        return AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: mime])
    }

    @objc private func didTapPlay() {
        if pendingRender != nil {
            if shouldPlay?() ?? true { pendingPlay = true }
            return
        }
        guard let url = videoURL, shouldPlay?() ?? true else { return }
        var responder: UIResponder? = self
        while responder != nil, !(responder is UIViewController) {
            responder = responder?.next
        }
        guard let viewController = responder as? UIViewController else { return }
        stopPlayback()
        let item = AVPlayerItem(asset: Self.playableAsset(for: url))
        let player = AVPlayer(playerItem: item)
        let playerVC = AVPlayerViewController()
        playerVC.player = player
        presentedPlayerVC = playerVC
        // 本地化批4支17：远程签名链接过期时播放项失败——回调调用方
        // 重拉条目只换新签名（已落盘的走本地文件、根本不进这里）。
        if !url.isFileURL {
            // 仅签名刷新流程保留远端播放器。本地播放生命周期交给系统控制器。
            self.player = player
            itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                DispatchQueue.main.async {
                    guard let self, self.player?.currentItem === item,
                          let controller = self.presentedPlayerVC, !controller.isBeingDismissed,
                          controller.presentingViewController != nil,
                          !self.signedRefreshAttempted, self.shouldPlay?() ?? true else { return }
                    self.signedRefreshAttempted = true
                    self.onSignedURLExpired?()
                }
            }
        }
        viewController.present(playerVC, animated: BearyMotion.animated(true)) { [weak self, weak playerVC] in
            guard let self, let playerVC, self.presentedPlayerVC === playerVC,
                  playerVC.presentingViewController != nil, !playerVC.isBeingDismissed else { return }
            guard self.shouldPlay?() ?? true else {
                self.stopPlayback()
                return
            }
            playerVC.player?.play()
        }
    }

    /// 停播：复用／离页时调；已弹出的系统播放器一并收起。
    func stopPlayback() {
        // Off-screen/retired playback must not auto-present when a pending
        // local probe completes. The still-current view can receive its URL.
        pendingPlay = false
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        let current = presentedPlayerVC?.player ?? player
        player = nil
        current?.pause()
        current?.replaceCurrentItem(with: nil)
        presentedPlayerVC?.player = nil
        if let presented = presentedPlayerVC, presented.presentingViewController != nil {
            presented.dismiss(animated: false)
        }
        presentedPlayerVC = nil
    }

    /// 复用清理：停播＋清封面＋回默认比，调用方再配新视频。
    func clear() {
        pendingRender = nil
        pendingPlay = false
        stopPlayback()
        onSignedURLExpired = nil
        shouldPlay = nil
        videoURL = nil
        posterImageView.bearySetImage(url: nil)
        durationBadge.isHidden = true
        durationLabel.text = nil
        setAspectRatio(Self.defaultAspectRatio)
        isHidden = true
    }
}
