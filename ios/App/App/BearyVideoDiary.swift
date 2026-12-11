import UIKit
import AVFoundation
import AVKit

// ===== 视频日记 App 端 =====
// 口径（待 Li 定，见 PR 正文）：单段最长 60 秒，只收 HEVC/H.264 的
// mov/mp4；压缩路上传前压缩到 720p H.264 mp4，首帧作封面；原图路人人可用
// （2026-12-11 Li 定；免费版单段上限 100MB、Plus 不限，见编辑器调用点）。
// 服务端契约：POST /beary/api/videos/upload {dataUrl, poster, duration, w, h}
// 回 {key, url, poster_key, poster_url}；entries 读写 video 字段
// （见 BearyAPI.EntryVideo）。服务端 diff 另备，本文件只做 App 端。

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
    /// 单段最长 60 秒（待 Li 定）。
    static let maxDuration: TimeInterval = 60
    /// 封面 JPEG 长边上限（仿图片缩略图尺寸口径放宽到 1280，见 PR 正文）。
    static let posterMaxSide: CGFloat = 1280
    /// 压缩等待上限：720p 重编码通常数秒内完成，超时按失败处理。
    static let exportTimeout: TimeInterval = 120
    /// 原图单段上限 100MB（免费版；Plus 不限。2026-12-11 Li 定原图上传
    /// 永久人人可用）：1080p 30 帧整段 60 秒能原图，1080p 60 帧刚好
    /// 卡线、超了回落，4K 基本回落 720p 压缩路。改数只改这一行＋文案一行。
    static let maxOriginalBytes = 100 * 1024 * 1024
    /// 分片上传单片字节数：5MB（服务端口径：除最后一片外每片不得小于
    /// 5MiB、单片封顶 10MB；part 以原始字节发，单请求 5MB，
    /// 远小于 Worker 100MB 请求体上限）。
    static let originalPartBytes = 5 * 1024 * 1024
    /// 单片失败重试次数（仅网络错；404/400/413 不重试）。
    static let maxPartAttempts = 3
    /// 单片请求超时（弱网下 5MB 片也可能传数十秒）。
    static let partTimeout: TimeInterval = 300

    /// 时长文案：m:ss（角标与编辑器视频行共用）。
    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    /// 源文件时长（秒）：读不出或无视频轨时返回对应错误。
    /// 回调在主线程。
    static func duration(of url: URL, completion: @escaping (Result<TimeInterval, BearyVideoDiaryError>) -> Void) {
        let asset = AVURLAsset(url: url)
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
    /// 超 60 秒／非 HEVC/H.264／无视频轨时直接失败，不静默截断或转码。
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
            guard seconds <= maxDuration else {
                DispatchQueue.main.async { completion(.failure(.tooLong)) }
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
            let outputURL = FileManager.default.temporaryDirectory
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
            guard let poster = posterImageData(for: outputURL) else {
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.posterFailed)) }
                return
            }
            let result = BearyCompressedVideo(
                fileURL: outputURL, duration: seconds,
                width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                posterData: poster.data, posterWidth: poster.w, posterHeight: poster.h)
            DispatchQueue.main.async { completion(.success(result)) }
        }
    }

    /// 原图直通＋封面：源 mov/mp4 → 无损直通（AVAssetExportPresetPassthrough，
    /// 只重封装、不重编码，HEVC 的杜比视界／HLG 增益信息原样保留）＋ 0 秒帧
    /// 封面 JPEG。位置元数据用 compressVideo 同款过滤（只留非位置项）；
    /// 时长／编码校验与 compressVideo 同款口径，超 60 秒／非 HEVC/H.264／
    /// 无视频轨直接失败，不静默截断或转码；直通本身失败返回 .prepareFailed，
    /// 调用方回落 720p。回调在主线程；成功时 fileURL 在 tmp 目录，调用方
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
            guard seconds <= maxDuration else {
                DispatchQueue.main.async { completion(.failure(.tooLong)) }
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
            let outputURL = FileManager.default.temporaryDirectory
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
            guard let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? Int), fileSize > 0 else {
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.prepareFailed)) }
                return
            }
            guard let poster = posterImageData(for: outputURL) else {
                try? FileManager.default.removeItem(at: outputURL)
                DispatchQueue.main.async { completion(.failure(.posterFailed)) }
                return
            }
            let result = BearyOriginalVideo(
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

/// 视频原图分片上传（人人可用；免费版单段上限 100MB、Plus 不限）：
/// 单次 POST 走不通——服务端 /beary/api/videos/upload 只收解码后 ≤50MB，
/// Worker 请求体上限 100MB，100MB 的 base64 JSON（约 133MB）两处全超；
/// 故分片传：init 建上传会话 → 每片 5MB 原始字节顺序传（单片失败重试
/// 3 次，仅网络错）→ complete 合成。片上传按 (uploadId, part) 幂等，
/// part 从 1 开始编号，重发同片覆盖；每片回包的 etag 随草稿持久化，
/// complete 时原样交回；杀 App 后凭草稿里存的 uploadId／nextPartIndex／
/// etag 续传，不用从头来。
/// 服务端协议（已上线 2026-12-01 00:25，主代理端到端亲验，见
/// ~/workspace/tmp-checks/video-direct-upload/e2e_multipart.py）：
/// POST /beary/api/videos/upload-init {ext, size, duration, w, h,
/// poster} → {upload_id, key, url, poster_key, poster_url}（不回
/// part_size，单片大小由客户端 originalPartBytes 定）；POST
/// /beary/api/videos/upload-part?upload_id=..&part=N（body 一片原始
/// 字节）→ {part_number, etag, size}；POST
/// /beary/api/videos/upload-complete {upload_id, parts: [{part_number,
/// etag}]} → {key, url, poster_key, poster_url, size}；POST
/// /beary/api/videos/upload-abort {upload_id} → {ok, aborted}。
/// init/part/complete 任一回 404 即会话不存在（或接口未部署），报
/// .unavailable，调用方按失败态留行重试，不静默降级 720p；
/// 404 时续传态同时清掉（死会话无法续传，重试即建新会话）。
enum BearyVideoChunkedUpload {
    /// 续传态（草稿里持久化，见 BearyDraftVideoItem）：uploadId 为空
    /// 即未建会话；nextPartIndex 是下一片序号（已确认的片不用重发）；
    /// etags 是已确认片的 etag（key=服务端片号，从 1 开始），complete
    /// 时原样交回——杀 App 续传时 etag 不能丢，否则 complete 会
    /// 400 part mismatch。
    struct ResumeState {
        var uploadId: String?
        var nextPartIndex: Int = 0
        var partSize: Int = 0
        var totalParts: Int = 0
        var etags: [Int: String] = [:]
    }

    struct Success {
        let key: String
        let posterKey: String
    }

    enum Failure: Error {
        /// 分片会话不存在（init/part/complete 回 404：接口未部署，
        /// 或会话已过期／已 abort）。
        case unavailable
        case network(APIError)
        case missingKey
        case cancelled
        case fileMissing
    }

    /// 取消服务端分片会话（fire-and-forget）：删视频／换片时清掉服务端
    /// 残留的 multipart 与封面对象；会话已不存在时服务端回
    /// {ok: true, aborted: false}，无害。失败不重试、不回传结果。
    static func abort(uploadId: String) {
        _ = BearyAPI.shared.uploadVideoAbort(uploadId: uploadId) { _ in }
    }

    /// 分片上传：fileURL 为本地原图文件（按片流式读，不整文件进内存）；
    /// posterData 为首帧封面 JPEG（init 时一起发，≤2MB）。
    /// progress／onResumeState／onTask 在后台队列回调；onResumeState 在
    /// 每次建会话／确认一片后回调（调用方持久化到草稿）；onTask 在每片
    /// 起传时回调在途任务（调用方存句柄做取消）；completion 在主线程。
    /// isCancelled 由调用方每片前检查（代次门控）。
    static func upload(
        fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int,
        fileSize: Int, posterData: Data, resume: ResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: ResumeState) -> Void,
        onTask: @escaping (_ task: URLSessionTask?) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<Success, Failure>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let finish: (Result<Success, Failure>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                finish(.failure(.fileMissing))
                return
            }
            defer { try? handle.close() }
            var state = resume
            // 未建会话：先 init（poster 随 init 发）；已建会话直接续传。
            // ext 由 mimeType 反推（mimeType 源自 BearyOriginalVideo：
            // ext == "mp4" ? "video/mp4" : "video/quicktime"，一一对应）。
            if state.uploadId == nil {
                guard !isCancelled() else {
                    finish(.failure(.cancelled))
                    return
                }
                let ext = mimeType == "video/mp4" ? "mp4" : "mov"
                let posterUrl = BearyImagePrep.dataURL(posterData)
                let initSemaphore = DispatchSemaphore(value: 0)
                var initResult: Result<VideoUploadInitResponse, APIError>?
                let initTask = BearyAPI.shared.uploadVideoInit(
                    duration: duration, width: width, height: height, size: fileSize,
                    ext: ext, poster: posterUrl) { result in
                    initResult = result
                    initSemaphore.signal()
                }
                onTask(initTask)
                _ = initSemaphore.wait(timeout: .now() + BearyVideoDiary.partTimeout)
                onTask(nil)
                guard !isCancelled() else {
                    finish(.failure(.cancelled))
                    return
                }
                switch initResult {
                case .success(let resp):
                    guard let uploadId = resp.uploadId, !uploadId.isEmpty else {
                        finish(.failure(.missingKey))
                        return
                    }
                    // 服务端不回 part_size：单片大小由客户端 originalPartBytes
                    // 定（5MB，符合服务端“除最后一片外 ≥5MiB、单片 ≤10MB”口径）。
                    state.uploadId = uploadId
                    state.partSize = BearyVideoDiary.originalPartBytes
                    state.totalParts = (fileSize + state.partSize - 1) / state.partSize
                    state.nextPartIndex = 0
                    state.etags = [:]
                    onResumeState(state)
                case .failure(let error):
                    if case .http(404, _) = error {
                        finish(.failure(.unavailable))
                    } else {
                        finish(.failure(.network(error)))
                    }
                    return
                case .none:
                    finish(.failure(.network(.network(URLError(.timedOut)))))
                    return
                }
            }
            guard let uploadId = state.uploadId, state.partSize > 0, state.totalParts > 0 else {
                finish(.failure(.missingKey))
                return
            }
            let total = Int64(fileSize)
            // 顺序传片：每片确认后才发下一片，续传态即时回调。
            // 服务端片号从 1 开始（本地 index 从 0 开始，part = index + 1）；
            // 每片回包的 etag 存进续传态，随草稿持久化，complete 时交回。
            while state.nextPartIndex < state.totalParts {
                guard !isCancelled() else {
                    finish(.failure(.cancelled))
                    return
                }
                let index = state.nextPartIndex
                let partNumber = index + 1
                let offset = index * state.partSize
                let length = min(state.partSize, fileSize - offset)
                guard length > 0,
                      let chunk = try? readChunk(handle: handle, offset: offset, length: length) else {
                    finish(.failure(.fileMissing))
                    return
                }
                var partOK = false
                var partEtag: String?
                var fatalError: Failure?
                var clearResumeOnFail = false
                for _ in 0..<BearyVideoDiary.maxPartAttempts {
                    guard !isCancelled() else { break }
                    let partSemaphore = DispatchSemaphore(value: 0)
                    var partResult: Result<VideoUploadPartResponse, APIError>?
                    let partTask = BearyAPI.shared.uploadVideoPart(
                        uploadId: uploadId, part: partNumber, data: chunk,
                        uploadProgress: { sent, _ in
                            let base = Int64(index * state.partSize)
                            progress(min(total, base + sent), total)
                        }) { result in
                        partResult = result
                        partSemaphore.signal()
                    }
                    onTask(partTask)
                    _ = partSemaphore.wait(timeout: .now() + BearyVideoDiary.partTimeout)
                    onTask(nil)
                    switch partResult {
                    case .success(let resp):
                        if let etag = resp.etag, !etag.isEmpty {
                            partEtag = etag
                            partOK = true
                        } else {
                            // 回包缺 etag 是服务端异常，按网络错重试。
                            Thread.sleep(forTimeInterval: 1)
                        }
                    case .failure(let error):
                        if case .http(404, _) = error {
                            // 会话已死（过期／已 abort）：续传态清掉，
                            // 重试即建新会话；本次按 unavailable 失败。
                            fatalError = .unavailable
                            clearResumeOnFail = true
                        } else if case .http(400, _) = error {
                            // 片校验错（片号／大小／首片容器不符），
                            // 重发同片也一样错，不重试。
                            fatalError = .network(error)
                        } else if case .http(413, _) = error {
                            fatalError = .network(error)
                        } else {
                            // 网络错才重试；同一片重试前等 1 秒。
                            Thread.sleep(forTimeInterval: 1)
                        }
                    case .none:
                        Thread.sleep(forTimeInterval: 1)
                    }
                    if partOK || fatalError != nil { break }
                }
                guard !isCancelled() else {
                    finish(.failure(.cancelled))
                    return
                }
                if let fatalError = fatalError {
                    if clearResumeOnFail {
                        onResumeState(ResumeState())
                    }
                    finish(.failure(fatalError))
                    return
                }
                guard partOK, let etag = partEtag else {
                    finish(.failure(.network(.network(URLError(.timedOut)))))
                    return
                }
                state.etags[partNumber] = etag
                state.nextPartIndex += 1
                onResumeState(state)
                progress(min(total, Int64(state.nextPartIndex * state.partSize)), total)
            }
            // 全片确认后合成：把每片的 etag 按片号交回服务端逐片核对。
            guard !isCancelled() else {
                finish(.failure(.cancelled))
                return
            }
            let parts = state.etags.sorted(by: { $0.key < $1.key })
                .map { (partNumber: $0.key, etag: $0.value) }
            guard parts.count == state.totalParts else {
                finish(.failure(.missingKey))
                return
            }
            let completeSemaphore = DispatchSemaphore(value: 0)
            var completeResult: Result<VideoUploadResponse, APIError>?
            let completeTask = BearyAPI.shared.uploadVideoComplete(uploadId: uploadId, parts: parts) { result in
                completeResult = result
                completeSemaphore.signal()
            }
            onTask(completeTask)
            _ = completeSemaphore.wait(timeout: .now() + BearyVideoDiary.partTimeout)
            onTask(nil)
            guard !isCancelled() else {
                finish(.failure(.cancelled))
                return
            }
            switch completeResult {
            case .success(let resp):
                guard let key = resp.key, let posterKey = resp.posterKey else {
                    finish(.failure(.missingKey))
                    return
                }
                finish(.success(Success(key: key, posterKey: posterKey)))
            case .failure(let error):
                if case .http(404, _) = error {
                    // 会话已死：续传态清掉，重试即建新会话。
                    onResumeState(ResumeState())
                    finish(.failure(.unavailable))
                } else if case .http(400, _) = error {
                    // etag 对不上／字节不全／片太小：同态重试也一样错，
                    // 续传态清掉，重试即建新会话从头传。
                    onResumeState(ResumeState())
                    finish(.failure(.network(error)))
                } else {
                    finish(.failure(.network(error)))
                }
            case .none:
                finish(.failure(.network(.network(URLError(.timedOut)))))
            }
        }
    }

    /// 按片流式读盘：seek 到片首、只读本片字节（不整文件进内存）。
    private static func readChunk(handle: FileHandle, offset: Int, length: Int) throws -> Data {
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: length), data.count == length else {
            throw NSError(domain: "BearyVideoChunkedUpload", code: -1)
        }
        return data
    }
}

/// 视频日记播放区（卡片与详情页共用）：封面＋居中播放钮＋右下角
/// 时长角标；点按用系统播放器 AVPlayerViewController 播签名 URL 流
/// （自带音量控制即声音开关，不自研播放器 UI）。复用／离页时调
/// stopPlayback() 停播。
final class BearyVideoPlayerView: UIView {
    private let posterImageView = UIImageView()
    private let playButton = UIButton(type: .system)
    private let durationBadge = UIView()
    private let durationLabel = UILabel()
    private var aspectConstraint: NSLayoutConstraint?
    private var videoURL: URL?
    private var player: AVPlayer?
    private weak var presentedPlayerVC: AVPlayerViewController?

    /// 封面加载后回调（长宽比已由本视图自行按实测图重算，调用方一般不用管）。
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
        addSubview(posterImageView)
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.setImage(UIImage(systemName: "play.circle.fill"), for: .normal)
        playButton.tintColor = .white
        playButton.contentVerticalAlignment = .fill
        playButton.contentHorizontalAlignment = .fill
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
        accessibilityLabel = NSLocalizedString("video_diary.play", comment: "")
        // 默认隐藏：调用方 configure 时才显现；卡片复用／无视频时不占位。
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 默认长宽比 16:9（封面图到之前先用它占位，见任务口径）。
    static let defaultAspectRatio: CGFloat = 16.0 / 9.0

    override func layoutSubviews() {
        super.layoutSubviews()
        durationBadge.layer.cornerRadius = durationBadge.bounds.height / 2
    }

    /// 封面按实测图重算长宽比（竖图不被 16:9 压扁）；图未到之前保持默认比。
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
    func configure(posterURL: URL?, videoURL: URL?, duration: TimeInterval?) {
        stopPlayback()
        self.videoURL = videoURL
        isHidden = false
        if let duration = duration {
            durationLabel.text = BearyVideoDiary.formattedDuration(duration)
            durationBadge.isHidden = false
            accessibilityValue = BearyVideoDiary.formattedDuration(duration)
        } else {
            durationBadge.isHidden = true
            accessibilityValue = nil
        }
        setAspectRatio(Self.defaultAspectRatio)
        posterImageView.bearySetImage(url: posterURL, placeholder: nil, onSuccess: { [weak self] image in
            guard let self = self, image.size.width > 0, image.size.height > 0 else { return }
            self.setAspectRatio(image.size.width / image.size.height)
            self.onPosterLoaded?(image)
        })
    }

    @objc private func didTapPlay() {
        guard let url = videoURL else { return }
        var responder: UIResponder? = self
        while responder != nil, !(responder is UIViewController) {
            responder = responder?.next
        }
        guard let viewController = responder as? UIViewController else { return }
        stopPlayback()
        let player = AVPlayer(url: url)
        self.player = player
        let playerVC = AVPlayerViewController()
        playerVC.player = player
        presentedPlayerVC = playerVC
        viewController.present(playerVC, animated: true) {
            player.play()
        }
    }

    /// 停播：复用／离页时调；已弹出的系统播放器一并收起。
    func stopPlayback() {
        player?.pause()
        player = nil
        if let presented = presentedPlayerVC, presented.presentingViewController != nil {
            presented.dismiss(animated: false)
        }
        presentedPlayerVC = nil
    }

    /// 复用清理：停播＋清封面＋回默认比，调用方再配新视频。
    func clear() {
        stopPlayback()
        videoURL = nil
        posterImageView.bearySetImage(url: nil)
        durationBadge.isHidden = true
        durationLabel.text = nil
        setAspectRatio(Self.defaultAspectRatio)
        isHidden = true
    }
}
