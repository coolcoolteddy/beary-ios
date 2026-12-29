import UIKit
import Photos
import PhotosUI
import CryptoKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// 按 entry.liveVideos[staticKey] 的原始配对播放。内容哈希只读本机，
// 历史服务器资源沿用私密图片会话。静帧始终由下层图片视图持有。
// 12/15 修复要求本地命中也提供实际文件。配对标识只补在可丢弃副本上。

enum BearyLivePhoto {
    /// App 端实况视频单条上限：10MB（原始 mov 大小，base64 之前算）。
    /// iOS 实况视频通常 2–5MB，10MB 覆盖绝大多数；超限在选图时直接拒收
    /// （toast 说明、不进图片条），不静默降级为静态图。
    static let maxVideoBytes = 10 * 1024 * 1024
    /// 单次实况元数据读取限时，独立于视频导出限时。
    static let livePhotoLoadTimeout: TimeInterval = 5

    static func videoDataURL(_ data: Data) -> String {
        return BearyImagePrep.dataURL(data, mimeType: "video/quicktime")
    }

    /// R12C：上传前清掉实况视频里的 GPS 位置元数据。拍摄时开了定位，
    /// MOV 文件级 QuickTime 元数据里会带 com.apple.quicktime.location.ISO6709；
    /// 原始字节原样上传会把经纬度存上服务端，违背 Info.plist「日记本身只保存
    /// 地点文字、不保存经纬度」的承诺。只删位置项，其余元数据（尤其 Live Photo
    /// 配对用的 content-identifier）原样保留，否则下载回来组装不成实况。
    /// 无位置项时原样返回，不重写；剥离失败返回 nil，调用方按读取失败处理，
    /// 不把带 GPS 的原始字节发出。AVAssetExportSession passthrough 只重写
    /// 容器、不重编码音视频轨。
    static func videoDataByStrippingLocation(_ data: Data) -> Data? {
        let tmpDir = BearyPaths.temporary
        let inputURL = tmpDir.appendingPathComponent("beary-live-strip-in-\(UUID().uuidString).mov")
        let outputURL = tmpDir.appendingPathComponent("beary-live-strip-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inputURL)
            try? FileManager.default.removeItem(at: outputURL)
        }
        do {
            try data.writeAtomically(to: inputURL)
        } catch {
            return nil
        }
        let asset = AVURLAsset(url: inputURL)
        let loadSemaphore = DispatchSemaphore(value: 0)
        asset.loadValuesAsynchronously(forKeys: ["metadata"]) {
            loadSemaphore.signal()
        }
        guard loadSemaphore.wait(timeout: .now() + livePhotoLoadTimeout) == .success else { return nil }
        var loadError: NSError?
        guard asset.statusOfValue(forKey: "metadata", error: &loadError) == .loaded else { return nil }
        let kept = asset.metadata.filter { !isLocationMetadataItem($0) }
        guard kept.count != asset.metadata.count else {
            // 无位置项：原样返回，不重写（本轮新选的图走这里居多）。
            return data
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return nil }
        session.outputURL = outputURL
        session.outputFileType = .mov
        session.metadata = kept
        let exportSemaphore = DispatchSemaphore(value: 0)
        session.exportAsynchronously {
            exportSemaphore.signal()
        }
        guard exportSemaphore.wait(timeout: .now() + 30) == .success,
              session.status == .completed else {
            session.cancelExport()
            return nil
        }
        guard let stripped = try? Data(contentsOf: outputURL), !stripped.isEmpty else { return nil }
        return stripped
    }

    /// 实况视频同裁（2026-12-19 Li 定）：静图裁剪框（显示空间归一化
    /// 坐标，Mantis CropInfo.cropRegion）原样套到配对视频逐帧裁，
    /// 裁后仍是实况，不再变静态。口径：
    /// - 全分辨率重编码（HighestQuality、renderSize 为裁后显示尺寸、
    ///   不缩边），色彩标记（primaries／transfer／matrix）从源轨
    ///   format description 抄到 videoComposition；导出后回读校验
    ///   content-identifier 与源一致、色彩标记未丢、HDR 源仍是
    ///   HEVC、源有 timed metadata 轨时导出仍有——任一不符返回
    ///   nil，调用方回落既有「裁后变静态」确认弹窗，不静默降级、
    ///   不把组装不成的实况留下来。
    /// - 静图与视频显示宽高比对不上（差 1% 以上）、clean aperture
    ///   与 naturalSize 不一致、任一轨起始时间非零、裁框过小，
    ///   一律返回 nil 走同一回落，不猜映射。
    /// - 音频轨全量复制；文件级元数据只删位置项（同剥离口径），
    ///   content-identifier 原值保留，静图侧组装时凭它盖章配对。
    /// 同步阻塞（信号量等导出），只能在后台队列调。
    static func croppedVideoData(_ data: Data, normalizedRect: CGRect, stillAspectRatio: CGFloat) -> Data? {
        guard normalizedRect.width > 0, normalizedRect.height > 0,
              stillAspectRatio > 0 else { return nil }
        let rect = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard rect.width > 0.02, rect.height > 0.02 else { return nil }
        let tmpDir = BearyPaths.temporary
        let inputURL = tmpDir.appendingPathComponent("beary-live-crop-in-\(UUID().uuidString).mov")
        let outputURL = tmpDir.appendingPathComponent("beary-live-crop-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inputURL)
            try? FileManager.default.removeItem(at: outputURL)
        }
        do {
            try data.writeAtomically(to: inputURL)
        } catch {
            return nil
        }
        let asset = AVURLAsset(url: inputURL)
        let loadSemaphore = DispatchSemaphore(value: 0)
        asset.loadValuesAsynchronously(forKeys: ["duration", "tracks", "metadata"]) {
            loadSemaphore.signal()
        }
        guard loadSemaphore.wait(timeout: .now() + livePhotoLoadTimeout) == .success else { return nil }
        var loadError: NSError?
        guard asset.statusOfValue(forKey: "tracks", error: &loadError) == .loaded,
              asset.statusOfValue(forKey: "duration", error: &loadError) == .loaded,
              let videoTrack = asset.tracks(withMediaType: .video).first else { return nil }
        // 轨起始非零时相对偏移（尤其 still-image-time）保不住，回落。
        for track in asset.tracks where CMTimeGetSeconds(track.timeRange.start) > 0.1 {
            return nil
        }
        let naturalSize = videoTrack.naturalSize
        guard naturalSize.width > 0, naturalSize.height > 0 else { return nil }
        if let cleanAperture = cleanApertureSize(of: videoTrack),
           abs(cleanAperture.width - naturalSize.width) > 1
            || abs(cleanAperture.height - naturalSize.height) > 1 {
            return nil
        }
        let displayRect = CGRect(origin: .zero, size: naturalSize)
            .applying(videoTrack.preferredTransform).standardized
        guard displayRect.width > 0, displayRect.height > 0 else { return nil }
        let videoAspect = displayRect.width / displayRect.height
        guard abs(videoAspect - stillAspectRatio) / stillAspectRatio < 0.01 else { return nil }
        // 裁框落到显示像素：原点与宽高都偶对齐（4:2:0 色度），
        // 只往内收不越界。
        let alignedMinX = (rect.minX * displayRect.width / 2).rounded(.down) * 2
        let alignedMinY = (rect.minY * displayRect.height / 2).rounded(.down) * 2
        let cropOrigin = CGPoint(
            x: displayRect.origin.x + alignedMinX,
            y: displayRect.origin.y + alignedMinY)
        let renderWidth = Int(((rect.maxX * displayRect.width - alignedMinX) / 2)
            .rounded(.down)) * 2
        let renderHeight = Int(((rect.maxY * displayRect.height - alignedMinY) / 2)
            .rounded(.down)) * 2
        guard renderWidth >= 16, renderHeight >= 16 else { return nil }
        guard let sourceIdentifier = contentIdentifier(of: asset) else { return nil }
        let sourceColor = colorTags(of: videoTrack)
        let sourceMetadataTrackCount = asset.tracks(withMediaType: .metadata).count

        let composition = AVMutableComposition()
        guard let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        do {
            try compositionVideoTrack.insertTimeRange(
                videoTrack.timeRange, of: videoTrack, at: .zero)
            for audioTrack in asset.tracks(withMediaType: .audio) {
                guard let compositionAudioTrack = composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
                try compositionAudioTrack.insertTimeRange(
                    audioTrack.timeRange, of: audioTrack, at: .zero)
            }
            // timed metadata（still-image-time）随轨复制，保配对时刻。
            for metadataTrack in asset.tracks(withMediaType: .metadata) {
                guard let compositionMetadataTrack = composition.addMutableTrack(
                    withMediaType: .metadata, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
                try compositionMetadataTrack.insertTimeRange(
                    metadataTrack.timeRange, of: metadataTrack, at: .zero)
            }
        } catch {
            return nil
        }
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: renderWidth, height: renderHeight)
        videoComposition.renderScale = 1
        if videoTrack.nominalFrameRate > 0 {
            videoComposition.frameDuration = CMTime(
                value: 1, timescale: CMTimeScale(videoTrack.nominalFrameRate.rounded()))
        } else if videoTrack.minFrameDuration.isValid,
                  CMTimeGetSeconds(videoTrack.minFrameDuration) > 0 {
            videoComposition.frameDuration = videoTrack.minFrameDuration
        } else {
            videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        }
        videoComposition.colorPrimaries = sourceColor.primaries
        videoComposition.colorTransferFunction = sourceColor.transfer
        videoComposition.colorYCbCrMatrix = sourceColor.matrix
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: videoTrack.timeRange.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(
            assetTrack: compositionVideoTrack)
        // 显示空间裁剪：preferredTransform 把自然坐标送到显示坐标，
        // 再整体平移 -cropOrigin 落进 renderSize；只改 tx／ty，
        // 旋转与镜像部分原样保留（前置镜像视频同理）。
        var transform = videoTrack.preferredTransform
        transform.tx -= cropOrigin.x
        transform.ty -= cropOrigin.y
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        guard let session = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        session.outputURL = outputURL
        session.outputFileType = .mov
        session.videoComposition = videoComposition
        if asset.statusOfValue(forKey: "metadata", error: &loadError) == .loaded {
            session.metadata = asset.metadata.filter { !isLocationMetadataItem($0) }
        }
        let exportSemaphore = DispatchSemaphore(value: 0)
        session.exportAsynchronously {
            exportSemaphore.signal()
        }
        guard exportSemaphore.wait(timeout: .now() + 60) == .success,
              session.status == .completed,
              let cropped = try? Data(contentsOf: outputURL), !cropped.isEmpty,
              cropped.count <= maxVideoBytes else {
            session.cancelExport()
            return nil
        }
        // 回读校验：配对标识、timed metadata、色彩／HDR 未降级。
        let exportedAsset = AVURLAsset(url: outputURL)
        let verifySemaphore = DispatchSemaphore(value: 0)
        exportedAsset.loadValuesAsynchronously(forKeys: ["tracks", "metadata"]) {
            verifySemaphore.signal()
        }
        guard verifySemaphore.wait(timeout: .now() + livePhotoLoadTimeout) == .success,
              exportedAsset.statusOfValue(forKey: "tracks", error: &loadError) == .loaded,
              let exportedTrack = exportedAsset.tracks(withMediaType: .video).first,
              contentIdentifier(of: exportedAsset) == sourceIdentifier else { return nil }
        if sourceMetadataTrackCount > 0,
           exportedAsset.tracks(withMediaType: .metadata).isEmpty {
            return nil
        }
        if hasStillImageTime(asset), !hasStillImageTime(exportedAsset) {
            return nil
        }
        let exportedColor = colorTags(of: exportedTrack)
        if let primaries = sourceColor.primaries, exportedColor.primaries != primaries {
            return nil
        }
        if let transfer = sourceColor.transfer, exportedColor.transfer != transfer {
            return nil
        }
        if let matrix = sourceColor.matrix, exportedColor.matrix != matrix {
            return nil
        }
        if isHDRTransfer(sourceColor.transfer),
           codecType(of: exportedTrack) != kCMVideoCodecType_HEVC {
            return nil
        }
        return cropped
    }

    /// 视频文件里的 Live Photo content identifier（文件级与轨级都扫，
    /// 与加载器组装时读法同口径）。
    static func contentIdentifier(of asset: AVAsset) -> String? {
        let candidates: [[AVMetadataItem]] = [asset.metadata] + asset.tracks.map { $0.metadata }
        var identifier: String?
        for item in candidates.joined() {
            guard isContentIdentifier(item), let value = item.stringValue, !value.isEmpty else { continue }
            if let identifier, value != identifier { return nil }
            identifier = value
        }
        return identifier
    }

    // AVMetadataItem.key is a raw QuickTime key, not an AVMetadataIdentifier.
    static func isContentIdentifier(_ item: AVMetadataItem) -> Bool {
        item.identifier == .quickTimeMetadataContentIdentifier
            || (item.identifier == nil && (item.key as? String) == AVMetadataKey.quickTimeMetadataKeyContentIdentifier.rawValue)
    }

    /// timed metadata 里有没有 still-image-time（Live Photo 配对
    /// 时刻）：扫 metadata 轨的元数据项标识。
    private static func hasStillImageTime(_ asset: AVAsset) -> Bool {
        for track in asset.tracks(withMediaType: .metadata) {
            for item in track.metadata {
                let key = item.identifier?.rawValue ?? (item.key as? String) ?? ""
                if key.contains("still-image-time") {
                    return true
                }
            }
        }
        return false
    }

    private static func codecType(of track: AVAssetTrack) -> CMVideoCodecType? {
        for description in track.formatDescriptions {
            guard CFGetTypeID(description as CFTypeRef) == CMFormatDescriptionGetTypeID()
            else { continue }
            let desc = description as! CMFormatDescription
            return CMFormatDescriptionGetMediaSubType(desc)
        }
        return nil
    }

    private static func isHDRTransfer(_ transfer: String?) -> Bool {
        guard let transfer = transfer else { return false }
        return transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            || transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    /// 源轨色彩标记（format description 扩展）；无标记返回全 nil，
    /// videoComposition 不设、导出走系统默认，与源同口径。
    private static func colorTags(of track: AVAssetTrack)
        -> (primaries: String?, transfer: String?, matrix: String?) {
        for description in track.formatDescriptions {
            guard CFGetTypeID(description as CFTypeRef) == CMFormatDescriptionGetTypeID()
            else { continue }
            let desc = description as! CMFormatDescription
            guard let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any] else {
                continue
            }
            return (
                primaries: extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String,
                transfer: extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
                matrix: extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String)
        }
        return (primaries: nil, transfer: nil, matrix: nil)
    }

    private static func cleanApertureSize(of track: AVAssetTrack) -> CGSize? {
        for description in track.formatDescriptions {
            guard CFGetTypeID(description as CFTypeRef) == CMFormatDescriptionGetTypeID()
            else { continue }
            let desc = description as! CMFormatDescription
            guard let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any],
                  let aperture = extensions[kCMFormatDescriptionExtension_CleanAperture as String]
                    as? [String: Any],
                  let width = aperture[kCMFormatDescriptionKey_CleanApertureWidth as String] as? NSNumber,
                  let height = aperture[kCMFormatDescriptionKey_CleanApertureHeight as String] as? NSNumber
            else { continue }
            return CGSize(width: width.doubleValue, height: height.doubleValue)
        }
        return nil
    }

    /// 位置元数据判定：文件级 QuickTime 位置项（ISO6709）与通用 location
    /// 键、旧式 udta ©xyz；其余元数据（content-identifier、创建时间等）
    /// 一律保留。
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

extension BearyImageURLs {
    /// 实况视频地址：liveKey 本身就是完整 R2 key（静态图 key + "_live"），
    /// 走与静态图同一端口，不拼 thumb 后缀。
    static func liveVideoURL(liveKey: String) -> URL? {
        return imageURL(key: liveKey, thumb: false)
    }
}

/// The entry owns the exact still → MOV association. Only the sync engines
/// install originals. This loader reads verified copies and writes disposable
/// PhotoKit inputs under the existing combined cache budget.
final class BearyLivePhotoLoader {
    static let shared = BearyLivePhotoLoader()

    enum Outcome {
        case ready(PHLivePhoto)
        case notSynced
        case failed
        case cancelled
    }

    private struct Request {
        let flight = InFlight()
        let still: String
        let movie: String
        let mode: PHImageContentMode
        let generation: UInt64
        let ticket: BearyLocalClearDurableState.LocalMutationTicket
        let token: BearyImageLoader.LocalPhotoRetryToken?
        let replayID: UUID?
        let localAdmission: (() -> Bool)?
        let currentAdmission: (() -> Bool)?
        let account: Int?
        let epoch: Int

        var isLocalPair: Bool {
            BearyCloudKitSync.isContentHash(still) && BearyCloudKitSync.isContentHash(movie)
        }

        var key: NSString {
            let owner = account.map(String.init) ?? "guest"
            let replay = replayID?.uuidString ?? "normal"
            return "\(replay)|\(owner)|\(epoch)|\(generation)|\(token?.generation ?? 0)|\(mode.rawValue)|\(still.utf8.count):\(still)\(movie)" as NSString
        }

        var movieCacheKey: String {
            // Old unscoped server responses have no account proof. Only
            // content-addressed cache entries can be verified across versions.
            if BearyCloudKitSync.isContentHash(movie) { return movie }
            return "legacy|\(account ?? -1)|\(movie)"
        }

        var authorized: Bool {
            if let token, !BearyImageLoader.shared.isLocalPhotoRetryCurrent(token) { return false }
            return BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && BearyImageLoader.shared.currentAccountId == account
                && BearyAPI.shared.authEpoch == epoch // local-first: allow local auth epoch getter only, no network
        }
    }

    // A lease owns one callback, never the shared transport. Every path
    // claims its callback under stateLock, including reentrant cancellation
    // during delivery to another subscriber.
    final class Lease {
        private let withdraw: () -> Void
        fileprivate init(_ withdraw: @escaping () -> Void) { self.withdraw = withdraw }
        func cancel() { withdraw() }
        deinit { cancel() }
    }

    private final class Subscriber {
        var completion: ((Outcome) -> Void)?
        init(_ completion: @escaping (Outcome) -> Void) { self.completion = completion }

        func take() -> ((Outcome) -> Void)? {
            defer { completion = nil }
            return completion
        }
    }

    private final class InFlight {
        var subscribers: [Subscriber] = []
        var network: URLSessionDataTask?
        var photoID: PHLivePhotoRequestID?
        var photoFinished = false
        // Only diskQueue touches this list, including cleanup after detachment.
        var inputs: [URL] = []
    }

    private static let diskQueue = DispatchQueue(label: "com.beary.live-disk", qos: .userInitiated)
    private let session = BearyPrivateImageSession.makeSession(maxConnectionsPerHost: 6)
    private let cache = NSCache<NSString, PHLivePhoto>()
    private let diskCacheTracker = BearyDiskCacheBudget.tracker
    private let stateLock = NSLock()
    private let diskWriteLock = BearyDiskCacheBudget.tracker.liveWriteLock
    private var generation: UInt64 = 0
    private var loads: [NSString: InFlight] = [:]
    private let bucket = BearyDiskCacheBudget.bucket

    private static var inputDirectory: URL? {
        BearyPaths.caches?.appendingPathComponent("BearyLiveCache").appendingPathComponent("inflight-v1")
    }

    // Both launch and the first loader use this once-only enqueue. Even if
    // launch runs late, no sweep can be queued behind a new flight's pin.
    private static let initialInputCleanup: Void = {
        diskQueue.async {
            if !removeInputDirectory() {
                BearyLog.debug(tag: "BearyLivePhoto", message: "abandoned input cleanup failed")
            }
        }
    }()

    static func scheduleInputCleanupAtLaunch() {
        _ = initialInputCleanup
    }

    // The explicit clear worker has closed admission and drained all writes.
    // Synchronize only removals, never wait for AV, PhotoKit or diskQueue.
    private static let inputRemovalLock = NSLock()

    static func clearInputsForLocalDataClear() -> Int {
        guard BearyLocalClearDurableState.captureLocalMutation() == nil else { return 1 }
        return removeInputDirectory() ? 0 : 1
    }

    private static func removeInputDirectory() -> Bool {
        guard let dir = inputDirectory else { return false }
        return inputRemovalLock.withLock {
            guard removeInput(at: dir) else { return false }
            // A missing child during recursive removal does not prove that
            // the directory disappeared. A denied stat is not absence either.
            do {
                _ = try FileManager.default.attributesOfItem(atPath: dir.path)
                return false
            } catch {
                return isMissingInput(error)
            }
        }
    }

    private static func removeInput(at url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return isMissingInput(error)
        }
    }

    private static func isMissingInput(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
    }

    private init() {
        cache.countLimit = 20
        Self.scheduleInputCleanupAtLaunch()
        // Retire subscribers synchronously. Disk work remains off main and
        // uses the original clear ticket, including after a failed clear.
        for name in [BearyLocalClearDurableState.didBeginNotification,
                     BearyAPI.authEpochDidChange] { // local-first: allow local session notification only
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.retire()
            }
        }
    }

    private func retire() {
        let stale = stateLock.withLock { () -> [InFlight] in
            generation &+= 1
            let stale = Array(loads.values)
            loads.removeAll()
            cache.removeAllObjects()
            return stale
        }
        for box in stale {
            cancelWork(box)
            DispatchQueue.main.async {
                for subscriber in box.subscribers {
                    let callback = self.stateLock.withLock { subscriber.take() }
                    callback?(.cancelled)
                }
            }
        }
    }

    // After detachment no producer can install or mutate another handle.
    // Cancellation may call us back synchronously. Never hold stateLock here.
    private func cancelWork(_ box: InFlight) {
        metadataQueue.async {
            self.pending.removeAll { $0.request.flight === box }
            if let job = self.reading.values.first(where: { $0.request.flight === box }) {
                self.cancelRead(job)
            }
        }
        box.network?.cancel()
        box.network = nil
        if let id = box.photoID { PHLivePhoto.cancelRequest(withRequestID: id) }
        discardInputs(box)
    }

    private func subscribe(_ completion: @escaping (Outcome) -> Void,
                           to box: InFlight, key: NSString) -> Lease {
        let subscriber = Subscriber(completion)
        box.subscribers.append(subscriber)
        return Lease { [weak self, weak box] in
            guard let self else { return }
            var last: InFlight?
            let callback = self.stateLock.withLock { () -> ((Outcome) -> Void)? in
                guard let callback = subscriber.take() else { return nil }
                if let box, self.loads[key] === box {
                    box.subscribers.removeAll { $0 === subscriber }
                    if box.subscribers.isEmpty { last = self.loads.removeValue(forKey: key) }
                }
                return callback
            }
            if let last { self.cancelWork(last) }
            if let callback { DispatchQueue.main.async { callback(.cancelled) } }
        }
    }

    func purgeAccount(_ id: Int) {
        diskWriteLock.lock()
        defer { diskWriteLock.unlock() }
        retire()
        if let caches = BearyPaths.caches {
            let dir = caches.appendingPathComponent("BearyLiveCache").appendingPathComponent(bucket)
            try? FileManager.default.removeItem(at: dir)
        }
        if !Self.removeInputDirectory() {
            BearyLog.debug(tag: "BearyLivePhoto", message: "account input cleanup failed")
        }
        diskCacheTracker.reset()
    }

    private func current(_ request: Request) -> Bool {
        request.authorized && stateLock.withLock { loads[request.key] === request.flight }
            && (request.currentAdmission?() ?? true)
    }

    private func fileURL(key: String, ext: String) -> URL? {
        BearyPaths.caches?.appendingPathComponent("BearyLiveCache").appendingPathComponent(bucket)
            .appendingPathComponent(BearyCrypto.sha256Hex(key) + "." + ext)
    }

    private func cachedFile(key: String, ext: String) -> URL? {
        guard let url = fileURL(key: key, ext: ext) else { return nil }
        return freshFile(url)
    }

    private func freshFile(_ url: URL) -> URL? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
              values.isRegularFile == true, let date = values.contentModificationDate,
              Date().timeIntervalSince(date) <= BearyDiskCacheBudget.maxAge else { return nil }
        return url
    }

    /// A successful Data read alone cannot satisfy PhotoKit. Return a URL
    /// only after the exact bytes have been materialized and verified.
    private func materialize(_ data: Data, key: String, ext: String, request: Request) -> URL? {
        guard !data.isEmpty, let url = fileURL(key: key, ext: ext) else { return nil }
        let verified = BearyLocalClearDurableState.withLocalMutation(request.ticket) {
            diskWriteLock.lock()
            defer { diskWriteLock.unlock() }
            guard current(request) else { return false }
            do {
                try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
                let original = FileManager.default.fileSize(at: url) ?? 0
                try data.writeAtomically(to: url)
                // Bytes exist even when verification or delivery subsequently fails.
                if diskCacheTracker.noteWritten(writtenDelta: Int64(data.count) - original) {
                    scheduleSweep(generation: request.generation)
                }
                return try Data(contentsOf: url, options: .mappedIfSafe) == data
            } catch {
                return false
            }
        }
        guard verified == true, current(request) else { return nil }
        return url
    }

    // The combined cache sweep can unlink a shared file from another queue.
    // Give AVFoundation and PhotoKit the same immutable, flight-owned input
    // outside the swept bucket, even across legacy retries and same-key reloads.
    private func pin(_ file: URL, expected: Data? = nil, request: Request) -> URL? {
        guard let dir = Self.inputDirectory else { return nil }
        return BearyLocalClearDurableState.withLocalMutation(request.ticket) { () -> URL? in
            diskWriteLock.lock()
            defer { diskWriteLock.unlock() }
            // The cached MOV has no fallback bytes. Hold the same lock from
            // its first freshness check through creation of the flight copy.
            guard current(request) else { return nil }
            guard expected != nil || freshFile(file) != nil else { return nil }
            let copy = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(file.pathExtension)
            request.flight.inputs.append(copy)
            do {
                try FileManager.ensureDirectory(at: dir)
                do {
                    try FileManager.default.copyItem(at: file, to: copy)
                } catch {
                    guard let expected else { return nil }
                    try expected.writeAtomically(to: copy)
                }
                if let expected, try Data(contentsOf: copy, options: .mappedIfSafe) != expected { return nil }
                return copy
            } catch {
                return nil
            }
        } ?? nil
    }

    private func discardInputs(_ box: InFlight) {
        Self.diskQueue.async {
            Self.inputRemovalLock.withLock {
                for file in box.inputs {
                    if !Self.removeInput(at: file) {
                        BearyLog.debug(tag: "BearyLivePhoto", message: "flight input cleanup failed")
                    }
                }
            }
            box.inputs.removeAll()
        }
    }

    private func scheduleSweep(generation stamp: UInt64) {
        Self.diskQueue.async { [weak self] in
            guard let self else { return }
            self.diskCacheTracker.sweepIfNeeded {
                self.stateLock.withLock { self.generation == stamp }
            }
        }
    }

    // Capture scope when the slot is bound, not when a recycled row enters
    // the viewport. Each restart has fresh transport and subscriber identities.
    typealias Start = (@escaping (Outcome) -> Void) -> Lease?

    func bind(staticKey: String, liveKey: String, contentMode: PHImageContentMode,
              localAdmission: (() -> Bool)? = nil, currentAdmission: (() -> Bool)? = nil) -> Start {
        let stamp = stateLock.withLock { generation }
        let account = BearyImageLoader.shared.currentAccountId
        let epoch = BearyAPI.shared.authEpoch // local-first: allow local auth epoch getter only, no network
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        let token = BearyImageLoader.shared.localPhotoRetryToken(
            url: BearyImageURLs.imageURL(key: staticKey, thumb: false))
        return { [self] completion in
            guard let ticket else { completion(.cancelled); return nil }
            let request = Request(still: staticKey, movie: liveKey, mode: contentMode,
                                  generation: stamp, ticket: ticket, token: token,
                                  replayID: localAdmission == nil ? nil : UUID(), localAdmission: localAdmission,
                                  currentAdmission: currentAdmission, account: account, epoch: epoch)
            return load(request, completion: completion)
        }
    }

    private func load(_ request: Request, completion: @escaping (Outcome) -> Void) -> Lease? {
        let key = request.key
        let box = request.flight
        stateLock.lock()
        guard generation == request.generation, request.authorized else {
            stateLock.unlock()
            completion(.cancelled)
            return nil
        }
        if let cached = cache.object(forKey: key) {
            stateLock.unlock()
            completion(.ready(cached))
            return nil
        }
        if let existing = loads[key] {
            let lease = subscribe(completion, to: existing, key: key)
            stateLock.unlock()
            return lease
        }
        let lease = subscribe(completion, to: box, key: key)
        loads[key] = box
        stateLock.unlock()

        // Only the box still registered for this pair may publish a final
        // result. Purge, duplicate callbacks and immediate retry can race.
        let finish: (Outcome) -> Void = { [self] result in
            DispatchQueue.main.async {
                self.stateLock.lock()
                guard self.loads[key] === box else { self.stateLock.unlock(); return }
                self.loads.removeValue(forKey: key)
                box.network = nil
                if case .ready(let photo) = result, request.isLocalPair, request.authorized, request.replayID == nil {
                    self.cache.setObject(photo, forKey: key)
                }
                self.stateLock.unlock()
                self.discardInputs(box)
                for subscriber in box.subscribers {
                    let callback = self.stateLock.withLock { subscriber.take() }
                    let valid = request.authorized && self.stateLock.withLock { self.generation == request.generation }
                        && (request.currentAdmission?() ?? true)
                    callback?(valid ? result : .cancelled)
                }
            }
        }
        Self.diskQueue.async { [self] in
            guard current(request), request.localAdmission?() ?? true else { finish(.cancelled); return }
            resolveMovie(request, finish: finish)
        }
        return lease
    }

    private func verifiedBytes(_ key: String) -> Data? {
        let candidates = BearyCloudKitSync.localMediaCandidates(forKey: key, createDirectories: false)
        return BearyCloudKitSync.firstVerifiedMediaData(candidates: candidates, expectedHash: key)
    }

    private func resolveMovie(_ request: Request, finish: @escaping (Outcome) -> Void) {
        guard current(request) else { finish(.cancelled); return }
        let key = request.movie
        let local = BearyCloudKitSync.isContentHash(key)
        if let cached = fileURL(key: request.movieCacheKey, ext: "mov"),
           let file = pin(cached, request: request),
           !local || BearyCloudKitSync.verifyMediaFile(at: file, expectedHash: key) {
            readMovie(file, request: request, retryLegacy: !local, finish: finish)
            return
        }
        if local {
            // Encrypted, absent and unverified copies are unavailable here.
            // Existing photo-slot recovery is not a MOV transport.
            guard let data = verifiedBytes(key) else { finish(.notSynced); return }
            prepareMovie(data, request: request, finish: finish)
            return
        }
        fetchLegacyMovie(request, finish: finish)
    }

    private func fetchLegacyMovie(_ request: Request, finish: @escaping (Outcome) -> Void) {
        guard current(request) else { finish(.cancelled); return }
        guard let account = request.account, account > 0,
              BearyAPI.shared.authAccountId == account else { // local-first: allow local auth identity getter only
            finish(.notSynced)
            return
        }
        guard let url = BearyImageURLs.liveVideoURL(liveKey: request.movie),
              BearyImageURLs.allowedMediaURL(url.absoluteString) != nil,
              BearyCloudKitSync.contentHashKey(forImageURL: url) == nil else {
            finish(.failed)
            return
        }
        let box = request.flight
        let task = session.dataTask(with: url) { [self] data, response, error in
            stateLock.withLock {
                if loads[request.key] === box { box.network = nil }
            }
            guard current(request) else { finish(.cancelled); return }
            guard error == nil, let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode), http.mimeType?.hasPrefix("video/") == true,
                  let data, !data.isEmpty else { finish(.failed); return }
            Self.diskQueue.async { self.prepareMovie(data, request: request, finish: finish) }
        }
        let accepted = stateLock.withLock { () -> Bool in
            guard loads[request.key] === box, request.authorized else { return false }
            box.network = task
            return true
        }
        if accepted { task.resume() } else { task.cancel(); finish(.cancelled) }
    }

    private func prepareMovie(_ data: Data, request: Request, finish: @escaping (Outcome) -> Void) {
        guard current(request) else { finish(.cancelled); return }
        guard let cached = materialize(data, key: request.movieCacheKey, ext: "mov", request: request),
              let file = pin(cached, expected: data, request: request) else {
            finish(.failed)
            return
        }
        readMovie(file, request: request, retryLegacy: false, finish: finish)
    }

    private func readMovie(_ file: URL, request: Request, retryLegacy: Bool, finish: @escaping (Outcome) -> Void) {
        let job = MetadataJob(request: request, file: file) { [self] identifier in
            // Back on diskQueue. Recheck the exact flight after suspension,
            // even for a same-key retry in the same account generation.
            guard current(request) else { finish(.cancelled); return }
            if let identifier {
                resolveStill(request, movie: file, id: identifier, finish: finish)
            } else if retryLegacy {
                fetchLegacyMovie(request, finish: finish)
            } else {
                // Re-copying a verified MOV cannot fix a missing identifier.
                finish(.failed)
            }
        }
        metadataQueue.async {
            guard self.current(request) else { finish(.cancelled); return }
            self.pending.append(job)
            self.startReads()
            // Even if both cancelled readers never acknowledge, queued
            // subscribers must not wait forever. Active reads get their own 5s.
            if self.reading[job.id] == nil {
                self.metadataQueue.asyncAfter(deadline: .now() + BearyLivePhoto.livePhotoLoadTimeout) { [weak job] in
                    guard let job, let index = self.pending.firstIndex(where: { $0 === job }) else { return }
                    self.pending.remove(at: index)
                    Self.diskQueue.async { job.completion(nil) }
                }
            }
        }
    }

    private func resolveStill(_ request: Request, movie: URL, id: String, finish: @escaping (Outcome) -> Void) {
        guard current(request) else { finish(.cancelled); return }
        let key = request.still
        if BearyCloudKitSync.isContentHash(key) {
            // Old .jpg cache entries may already be stamped for a different
            // movie. Accept a byte-exact original only.
            if let data = verifiedBytes(key) ?? diskWriteLock.withLock({
                cachedFile(key: key, ext: "jpg").flatMap {
                    BearyCloudKitSync.firstVerifiedMediaData(candidates: [$0], expectedHash: key)
                }
            }) {
                assemble(data, request: request, movie: movie, id: id, finish: finish)
                return
            }
        }
        if request.replayID != nil { finish(.notSynced); return }
        // Reuse the original-size image loader for its registered own-media
        // and disk caches, hash miss reporting and authenticated legacy GET.
        guard let url = BearyImageURLs.imageURL(key: key, thumb: false),
              BearyImageURLs.allowedMediaURL(url.absoluteString) != nil else { finish(.failed); return }
        if BearyCloudKitSync.isContentHash(key), BearyCloudKitSync.contentHashKey(forImageURL: url) != key {
            finish(.notSynced)
            return
        }
        guard current(request) else { finish(.cancelled); return }
        BearyImageLoader.shared.loadImageData(url: url) { [self] result in
            guard current(request) else { finish(.cancelled); return }
            switch result {
            case .success(let data):
                Self.diskQueue.async { self.assemble(data, request: request, movie: movie, id: id, finish: finish) }
            case .failure(.notSynced): finish(.notSynced)
            case .failure(.cancelled): finish(.cancelled)
            case .failure: finish(.failed)
            }
        }
    }

    private func assemble(_ still: Data, request: Request, movie: URL, id: String,
                          finish: @escaping (Outcome) -> Void) {
        guard current(request) else { finish(.cancelled); return }
        guard let prepared = Self.pairedStill(still, id: id),
              let placeholder = UIImage(data: still) else { finish(.failed); return }
        let pair = "paired-v2|\(request.movieCacheKey.utf8.count):\(request.movieCacheKey)\(request.still)|\(BearyCrypto.sha256Hex(prepared.data))"
        let file: URL
        if let cached = cachedFile(key: pair, ext: prepared.ext),
           (try? Data(contentsOf: cached, options: .mappedIfSafe)) == prepared.data {
            file = cached
        } else if let written = materialize(prepared.data, key: pair, ext: prepared.ext, request: request) {
            file = written
        } else {
            finish(.failed)
            return
        }
        guard let pinnedStill = pin(file, expected: prepared.data, request: request),
              FileManager.default.fileExists(atPath: movie.path) else { finish(.failed); return }
        guard current(request) else { finish(.cancelled); return }
        let box = request.flight
        let photoID = PHLivePhoto.request(withResourceFileURLs: [pinnedStill, movie], placeholderImage: placeholder,
                                     targetSize: .zero, contentMode: request.mode) { [self] photo, info in
            let cancelled = (info[PHLivePhotoInfoCancelledKey] as? NSNumber)?.boolValue == true
            if !cancelled, (info[PHLivePhotoInfoIsDegradedKey] as? NSNumber)?.boolValue == true { return }
            let terminal = stateLock.withLock { () -> Bool in
                guard loads[request.key] === box, !box.photoFinished else { return false }
                box.photoFinished = true
                box.photoID = nil
                return true
            }
            guard terminal else { return }
            if cancelled {
                finish(.cancelled)
            } else if info[PHLivePhotoInfoErrorKey] == nil, let photo {
                finish(.ready(photo))
            } else {
                finish(.failed)
            }
        }
        // Both the terminal callback and the last withdrawal may precede
        // request() returning its ID. Only an abandoned request needs cancel.
        let abandoned = stateLock.withLock { () -> Bool in
            if box.photoFinished { return false }
            guard loads[request.key] === box else { return true }
            box.photoID = photoID
            return false
        }
        if abandoned { PHLivePhoto.cancelRequest(withRequestID: photoID) }
    }

    // Only metadataQueue owns the FIFO, active slots and cancellation handles.
    // A deadline competes with completion by job identity, never by pair key.
    private final class MetadataJob {
        let id = UUID()
        let request: Request
        let file: URL
        let completion: (String?) -> Void
        var cancel: (() -> Void)?

        init(request: Request, file: URL, completion: @escaping (String?) -> Void) {
            self.request = request
            self.file = file
            self.completion = completion
        }
    }

    private let metadataQueue = DispatchQueue(label: "com.beary.live-metadata", qos: .userInitiated)
    private var pending: [MetadataJob] = []
    private var reading: [UUID: MetadataJob] = [:]
    private var occupied = Set<UUID>()

    private func startReads() {
        while occupied.count < 2, !pending.isEmpty {
            let job = pending.removeFirst()
            guard current(job.request) else {
                Self.diskQueue.async { job.completion(nil) }
                continue
            }
            let id = job.id
            occupied.insert(id)
            reading[id] = job
            job.cancel = Self.movieIdentifier(job.file) { identifier in
                self.metadataQueue.async { self.endRead(id, identifier: identifier) }
            }
            metadataQueue.asyncAfter(deadline: .now() + BearyLivePhoto.livePhotoLoadTimeout) { [weak job] in
                if let job { self.cancelRead(job) }
            }
        }
    }

    // Timeout and withdrawal retire logical work immediately. Cancellation
    // is cooperative, so only the reader's actual exit releases capacity.
    private func cancelRead(_ job: MetadataJob) {
        guard reading.removeValue(forKey: job.id) != nil else { return }
        job.cancel?()
        job.cancel = nil
        Self.diskQueue.async { job.completion(nil) }
    }

    private func endRead(_ id: UUID, identifier: String?) {
        guard occupied.remove(id) != nil else { return }
        if let job = reading.removeValue(forKey: id) {
            job.cancel = nil
            Self.diskQueue.async { job.completion(identifier) }
        }
        startReads()
    }

    private static func movieIdentifier(_ file: URL, completion: @escaping (String?) -> Void) -> () -> Void {
        let asset = AVURLAsset(url: file)
        let task = Task.detached(priority: .userInitiated) { () -> String? in
            do {
                try Task.checkCancellation()
                let tracks = try await asset.load(.tracks)
                guard tracks.contains(where: { $0.mediaType == .video }) else { return nil }
                var groups = [try await asset.load(.metadata)]
                for track in tracks {
                    try Task.checkCancellation()
                    groups.append(try await track.load(.metadata))
                }
                var identifier: String?
                for item in groups.joined() where BearyLivePhoto.isContentIdentifier(item) {
                    try Task.checkCancellation()
                    guard let value = try await item.load(.stringValue), !value.isEmpty else { continue }
                    if let identifier, value != identifier { return nil }
                    identifier = value
                }
                return identifier
            } catch {
                return nil
            }
        }
        Task.detached(priority: .userInitiated) { completion(await task.value) }
        return {
            task.cancel()
            asset.cancelLoading()
        }
    }

    private static func acceptsStillIdentifier(_ existing: Any?, movieID: String) -> Bool {
        guard let existing else { return true }
        return existing as? String == movieID
    }

    /// Keep a matching original byte-for-byte. A different existing identifier
    /// is a conflict, not permission to relabel a different photo. Only an
    /// untagged still may acquire the MOV identifier on a disposable copy.
    private static func pairedStill(_ data: Data, id: String) -> (data: Data, ext: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              let ext = UTType(type as String)?.preferredFilenameExtension,
              var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return nil }
        let makerKey = kCGImagePropertyMakerAppleDictionary as String
        var maker = properties[makerKey] as? [String: Any] ?? [:]
        guard acceptsStillIdentifier(maker["17"], movieID: id) else { return nil }
        if maker["17"] != nil { return (data, ext) }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else { return nil }
        maker["17"] = id
        properties[makerKey] = maker
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        let gainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap)
        if let gainMap {
            CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, gainMap)
        }
        guard CGImageDestinationFinalize(destination),
              let check = CGImageSourceCreateWithData((output as Data) as CFData, nil),
              let tags = CGImageSourceCopyPropertiesAtIndex(check, 0, nil) as? [String: Any],
              let stamped = tags[makerKey] as? [String: Any], stamped["17"] as? String == id,
              gainMap == nil || CGImageSourceCopyAuxiliaryDataInfoAtIndex(check, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
        else { return nil }
        return (output as Data, ext)
    }
}


/// 实况覆盖层：盖在原 UIImageView 槽位之上，平时隐藏（原静态帧可见），
/// 实况就绪后显现，长按由调用方调 startPlayback；自身不接任何手势，
/// 点按/滑动/缩放等原有交互一律透传给下层视图。
/// 角标与加载态：只要配了 liveKey 就亮左上“实况”角标（网页版同款：
/// 黑底 55%、白字 11pt bold、左上 6pt），加载中亮“实况”＋居中转圈；
/// 加载失败时角标改写“实况加载失败”，与就绪态区分开——用户能分清
/// “是实况但没加载出来”还是“根本不是实况”；失败时长按重试一次。
/// 读屏（第 25 轮 71、72）：角标是本视图唯一的无障碍元素，上面挂
/// “播放实况／重试实况”自定义操作，失败时标签也说明加载失败。

/// 详情页与卡片共用的实况长按接线（可复用资源 26 遍第 6 条）：两处 setLiveOverlay
/// 与 liveLongPressed 原逐字相同，抽到这里；灯箱实现刻意不同，不并入。
/// 0.4 秒长按播实况；began 立 3 秒点按压制，ended/cancelled 抬手补 0.35 秒窗
/// （按住超 0.35 秒后的抬手仍在 began 的 3 秒窗内，不缩短）。
enum BearyLiveLongPress {
    static let minimumPressDuration: TimeInterval = 0.4
    static let playbackSuppressDuration: TimeInterval = 3
    static let releaseSuppressDuration: TimeInterval = 0.35

    /// 有 liveKey 时配覆盖层并给槽位挂长按手势（只挂实况槽）；无 liveKey 时清覆盖层并摘手势。
    /// presses 以 inout 传入：新建的手势存回对应槽位，摘下时置 nil。
    /// 手势目标仍是调用方自己（须持有槽位数组的对象），故 setup 与处理分开：
    /// 这里只负责挂手势，处理走下方的 handleLongPress。
    static func setLiveOverlay(index: Int, staticKey: String?, liveKey: String?,
                               liveViews: [BearyLivePhotoView], slots: [UIImageView],
                               presses: inout [UILongPressGestureRecognizer?],
                               target: Any?, action: Selector) {
        guard index >= 0, index < liveViews.count, index < slots.count,
              index < presses.count else { return }
        let overlay = liveViews[index]
        let slot = slots[index]
        if let liveKey = liveKey, !liveKey.isEmpty, let staticKey = staticKey, !staticKey.isEmpty {
            overlay.configure(staticKey: staticKey, liveKey: liveKey)
            if presses[index] == nil {
                let press = UILongPressGestureRecognizer(target: target, action: action)
                press.minimumPressDuration = minimumPressDuration
                slot.addGestureRecognizer(press)
                presses[index] = press
            }
        } else {
            overlay.clear()
            if let press = presses[index] {
                slot.removeGestureRecognizer(press)
                presses[index] = nil
            }
        }
    }

    /// 点是否落在实况照片区域：命中视图及其祖先的直接子视图里有可见且
    /// 已配 liveKey 的实况覆盖层即算（覆盖层本身不接触摸，命中落到槽位/
    /// 格子上）。多选长按入口凭此避让：实况图上长按只播实况，图片外
    /// 长按才进多选（2026-12-15 Li 定）；非实况图无覆盖层，照常进多选。
    static func isLivePhotoArea(_ hitView: UIView?) -> Bool {
        var view = hitView
        while let current = view {
            if let overlay = current as? BearyLivePhotoView, !overlay.isHidden, overlay.hasLiveKey {
                return true
            }
            if current.subviews.contains(where: {
                guard let overlay = $0 as? BearyLivePhotoView else { return false }
                return !overlay.isHidden && overlay.hasLiveKey
            }) {
                return true
            }
            view = current.superview
        }
        return false
    }

    /// 长按处理：began 播实况并立 3 秒点按压制；ended/cancelled 抬手补 0.35 秒窗。
    static func handleLongPress(_ sender: UILongPressGestureRecognizer, liveViews: [BearyLivePhotoView]) {
        let index = sender.view?.tag ?? -1
        guard index >= 0, index < liveViews.count else { return }
        handleLongPress(sender, overlay: liveViews[index])
    }

    /// 单覆盖层版（时间线缩略图/九宫格格子自带覆盖层，不走槽位数组）。
    static func handleLongPress(_ sender: UILongPressGestureRecognizer, overlay: BearyLivePhotoView) {
        if sender.state == .began {
            // 震动由 startPlayback 统一给（手动才震，自动播放不震）。
            _ = overlay.startPlayback()
            // 抬手点按压制：播完抬手那次点按不进灯箱（3 秒覆盖按住时长）。
            overlay.suppressTapUntil = Date().addingTimeInterval(playbackSuppressDuration)
        } else if sender.state == .ended || sender.state == .cancelled {
            // 松手即停（2026-12-15 Li 定）：长按播、抬手停，不播完整段。
            overlay.stopPlayback()
            let until = Date().addingTimeInterval(releaseSuppressDuration)
            if let existing = overlay.suppressTapUntil, existing > until {
                // 按住超 0.35 秒后的抬手仍在 began 的 3 秒窗内，不缩短。
            } else {
                overlay.suppressTapUntil = until
            }
        }
    }
}

final class BearyLivePhotoView: UIView {
    private let liveView = PHLivePhotoView()
    /// 自动播放是否带声（2026-12-22 Li 定）：默认静音，只有灯箱（点进去）
    /// 建覆盖层时传 true；长按/读屏主动播一律有声，见 startPlayback。
    private let autoplayWithSound: Bool
    private var photoContentMode: PHImageContentMode
    private var currentLiveKey: String?
    private var loadToken = 0
    private var lease: BearyLivePhotoLoader.Lease?
    private var resumeLoad: ((Int) -> BearyLivePhotoLoader.Lease?)?
    private var viewportObservers: [NSKeyValueObservation] = []
    /// 失败后长按重试要用的 key（configure 时记下，clear 时清掉）。
    private var pendingStaticKey: String?
    private var pendingLiveKey: String?
    private var isLoading = false
    /// 实况加载失败后为真：角标改写失败文案、读屏操作改成重试（第 25 轮 72）。
    private var loadFailed = false
    private var waitingForSync = false
    private var stillToken: BearyImageLoader.LocalPhotoRetryToken?
    private let badgeView = UIView()
    private let badgeLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    /// 长按播完抬手时，调用方凭此压住紧随其后的那次点按（防长按变进灯箱）。
    var suppressTapUntil: Date?

    /// 轮播完整显示（aspect fit）／横列裁切（aspectFill）切换：
    /// 调用方按图片排版档调用，静态帧与实况播放同口径不裁切。
    func setPhotoContentMode(_ mode: PHImageContentMode) {
        if photoContentMode != mode { clear() }
        photoContentMode = mode
        liveView.contentMode = (mode == .aspectFill) ? .scaleAspectFill : .scaleAspectFit
    }

    var hasLivePhoto: Bool {
        return liveView.livePhoto != nil
    }

    /// 已配实况 key（加载中/失败都为真）：角标可见时为真，长按可重试。
    var hasLiveKey: Bool {
        return pendingLiveKey != nil
    }

    init(contentMode: PHImageContentMode, autoplayWithSound: Bool = false) {
        self.photoContentMode = contentMode
        self.autoplayWithSound = autoplayWithSound
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        isHidden = true
        liveView.translatesAutoresizingMaskIntoConstraints = false
        liveView.isUserInteractionEnabled = false
        liveView.contentMode = (contentMode == .aspectFill) ? .scaleAspectFill : .scaleAspectFit
        liveView.backgroundColor = .clear
        // 默认静音：自动播放不许突然出声；每次播放前由 play(withSound:)
        // 按入口显式设，播完/停播/复用再落回静音，防串声。
        liveView.isMuted = true
        liveView.delegate = self
        addSubview(liveView)
        NSLayoutConstraint.activate([
            liveView.topAnchor.constraint(equalTo: topAnchor),
            liveView.bottomAnchor.constraint(equalTo: bottomAnchor),
            liveView.leadingAnchor.constraint(equalTo: leadingAnchor),
            liveView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        // “实况”角标（网页版 liveBadgeHtml 同款）：黑底 55%、白字 11pt bold、
        // pill 圆角、左上 6pt；只在配了 liveKey 时显现。
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.backgroundColor = UIColor(white: 0, alpha: 0.55)
        badgeView.clipsToBounds = true
        badgeView.isHidden = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.text = NSLocalizedString("live_photo.badge", comment: "")
        // 2026-11-08 实况角标单列 11 bold 语义档（Li 定，T3-D2）：尺寸不变，跟系统字号。
        badgeLabel.font = BearyDynamicType.liveBadgeFont()
        badgeLabel.adjustsFontForContentSizeCategory = true
        badgeLabel.textColor = .white
        badgeLabel.isAccessibilityElement = true
        badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.badge", comment: "")
        badgeView.addSubview(badgeLabel)
        addSubview(badgeView)
        NSLayoutConstraint.activate([
            badgeView.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.tightGap),
            badgeView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.tightGap),
            badgeLabel.topAnchor.constraint(equalTo: badgeView.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeView.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -8),
        ])
        // 加载圈：居中、白、加载中才转；静态帧仍在下层可见，转圈只表示
        // “实况视频还在下”，不是整图加载。
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.hidesWhenStopped = true
        for name in [BearyLocalClearDurableState.didBeginNotification,
                     BearyAPI.authEpochDidChange] { // local-first: allow local session notification only
            NotificationCenter.default.addObserver(self, selector: #selector(retireOverlay), name: name, object: nil)
        }
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func retireOverlay() { clear() }

    /// 读屏操作与失败说明（第 25 轮 71、72）：角标是本视图唯一的无障碍
    /// 元素，在它上面挂自定义操作——就绪时“播放实况”，失败时“重试实况”；
    /// 失败时角标文字与读屏标签都说明加载失败，加载中不挂操作。
    private func updateAccessibility() {
        if waitingForSync {
            badgeLabel.text = NSLocalizedString("live_photo.waiting", comment: "")
            badgeLabel.accessibilityLabel = badgeLabel.text
            badgeLabel.accessibilityHint = NSLocalizedString("live_photo.waiting_hint", comment: "")
            badgeLabel.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: NSLocalizedString("live_photo.retry_action", comment: "")) { [weak self] _ in
                    self?.startPlayback() ?? false
                }
            ]
        } else if loadFailed {
            badgeLabel.text = NSLocalizedString("live_photo.badge_load_failed", comment: "")
            badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.load_failed_accessibility", comment: "")
            badgeLabel.accessibilityHint = NSLocalizedString("live_photo.load_failed_hint", comment: "")
            badgeLabel.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: NSLocalizedString("live_photo.retry_action", comment: "")) { [weak self] _ in
                    return self?.startPlayback() ?? false
                }
            ]
        } else if liveView.livePhoto != nil {
            badgeLabel.text = NSLocalizedString("live_photo.badge", comment: "")
            badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.badge", comment: "")
            // 审查批2-31：就绪态补长按提示（自定义 action「播放实况」已有）。
            badgeLabel.accessibilityHint = NSLocalizedString("live_photo.hint_play", comment: "")
            badgeLabel.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: NSLocalizedString("live_photo.play_action", comment: "")) { [weak self] _ in
                    return self?.startPlayback() ?? false
                }
            ]
        } else {
            badgeLabel.text = NSLocalizedString("live_photo.badge", comment: "")
            badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.badge", comment: "")
            badgeLabel.accessibilityHint = isLoading ? NSLocalizedString("live_photo.loading_hint", comment: "") : nil
            badgeLabel.accessibilityCustomActions = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        badgeView.layer.cornerRadius = badgeView.bounds.height / 2
        refreshVisibility()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, liveView.livePhoto != nil { stopPlayback() }
        observeViewport()
    }

    // A horizontally paged slot can leave the viewport without leaving its
    // window. Observe only while waiting for a result, including nested grids.
    private func observeViewport() {
        viewportObservers.removeAll()
        if window != nil, resumeLoad != nil {
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    viewportObservers.append(scroll.observe(\.contentOffset) { [weak self] _, _ in
                        self?.refreshVisibility()
                    })
                }
                // ChromePages hides an ordinary ancestor without detaching
                // the page or changing any scroll offset.
                viewportObservers.append(view.observe(\.isHidden) { [weak self] _, _ in
                    self?.refreshVisibility()
                })
                ancestor = view.superview
            }
        }
        refreshVisibility()
    }

    private var inViewport: Bool {
        guard let window, !isHidden, !bounds.isEmpty else { return false }
        var rect = convert(bounds, to: window).intersection(window.bounds)
        var ancestor = superview
        while let view = ancestor, !rect.isEmpty {
            if view.isHidden { return false }
            if view.clipsToBounds || view is UIScrollView {
                rect = rect.intersection(view.convert(view.bounds, to: window))
            }
            ancestor = view.superview
        }
        return !rect.isEmpty
    }

    /// staticKey/liveKey 任一为空即按无实况处理（旧静态图、非实况图走这里）。
    /// 同一资源对重复调用不重复加载；换 key 时旧加载回包凭 token 丢弃。
    /// 有 liveKey 即亮角标＋转圈（加载中/失败都亮角标，见类注释）。
    private var lastReplayEvidence: UUID?
    var isWaitingForLocalPair: Bool { waitingForSync && !isLoading }

    private func refreshVisibility() {
        guard let resumeLoad else { return }
        guard inViewport else {
            guard lease != nil else { return }
            loadToken += 1
            lease?.cancel()
            lease = nil
            spinner.stopAnimating()
            return
        }
        guard lease == nil else { return }
        loadToken += 1
        let token = loadToken
        if !waitingForSync { spinner.startAnimating() }
        let started = resumeLoad(token)
        // A cache hit can finish or rebind inline.
        if token == loadToken { lease = started }
    }

    private func endLoading() {
        resumeLoad = nil
        viewportObservers.removeAll()
        lease = nil
        isLoading = false
    }

    /// A single newly installed original for this exact pair permits one
    /// silent, local-only retry after strict source admission. Manual playback
    /// and ordinary configure keep their existing behavior.
    func retryRecoveredLocalPair(staticKey: String, liveKey: String,
                                 localAdmission: @escaping () -> Bool,
                                 currentAdmission: @escaping () -> Bool,
                                 ownerIsCurrent: @escaping () -> Bool) {
        guard isWaitingForLocalPair, pendingStaticKey == staticKey, pendingLiveKey == liveKey,
              BearyCloudKitSync.isContentHash(staticKey), BearyCloudKitSync.isContentHash(liveKey),
              let stillToken, BearyImageLoader.shared.isLocalPhotoRetryCurrent(stillToken),
              let evidence = BearyCloudKitSync.recoveredMediaInstallToken(key: liveKey),
              evidence != lastReplayEvidence, ownerIsCurrent() else { return }
        lastReplayEvidence = evidence
        isLoading = true
        let mode = photoContentMode
        let start = BearyLivePhotoLoader.shared.bind(staticKey: staticKey, liveKey: liveKey,
                                                     contentMode: mode, localAdmission: localAdmission,
                                                     currentAdmission: currentAdmission)
        resumeLoad = { [weak self] token in
            guard let self else { return nil }
            guard ownerIsCurrent(), BearyCloudKitSync.recoveredMediaInstallToken(key: liveKey) == evidence else {
                self.endLoading()
                return nil
            }
            return start { [weak self] outcome in
                guard let self, token == self.loadToken, self.photoContentMode == mode,
                      self.pendingStaticKey == staticKey, self.pendingLiveKey == liveKey else { return }
                guard self.inViewport else { self.refreshVisibility(); return }
                self.endLoading()
                guard ownerIsCurrent(), case .ready(let photo) = outcome else { return }
                self.liveView.livePhoto = photo
                self.currentLiveKey = liveKey
                self.waitingForSync = false
                self.loadFailed = false
                self.updateAccessibility()
            }
        }
        observeViewport()
    }

    func configure(staticKey: String?, liveKey: String?) {
        guard let staticKey = staticKey, !staticKey.isEmpty,
              let liveKey = liveKey, !liveKey.isEmpty else {
            clear()
            return
        }
        if liveKey == currentLiveKey, pendingStaticKey == staticKey,
           stillToken.map({ BearyImageLoader.shared.isLocalPhotoRetryCurrent($0) }) ?? true {
            return
        }
        clear()
        stillToken = BearyImageLoader.shared.localPhotoRetryToken(
            url: BearyImageURLs.imageURL(key: staticKey, thumb: false))
        currentLiveKey = liveKey
        pendingStaticKey = staticKey
        pendingLiveKey = liveKey
        lastReplayEvidence = BearyCloudKitSync.recoveredMediaInstallToken(key: liveKey)
        isLoading = true
        loadFailed = false
        isHidden = false
        // 角标/转圈淡入（减动效/未入窗时 setHidden 与 alpha 直设终值）。
        BearyMotion.setHidden(false, on: badgeView)
        if BearyMotion.animated(true), window != nil {
            spinner.alpha = 0
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.spinner.alpha = 1
            }
        } else {
            spinner.alpha = 1
        }
        updateAccessibility()
        let mode = photoContentMode
        let start = BearyLivePhotoLoader.shared.bind(staticKey: staticKey, liveKey: liveKey, contentMode: mode)
        resumeLoad = { [weak self] token in
            start { [weak self] outcome in
                guard let self, token == self.loadToken, self.photoContentMode == mode,
                      self.currentLiveKey == liveKey, self.pendingStaticKey == staticKey else { return }
                guard self.inViewport else { self.refreshVisibility(); return }
                self.endLoading()
                // 转圈淡出再停；淡出窗内换了新加载（token 变）则不误停新圈。
                if BearyMotion.animated(true), self.window != nil {
                    UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                        self.spinner.alpha = 0
                    }, completion: { [weak self] finished in
                        guard finished, let self = self, token == self.loadToken else { return }
                        self.spinner.stopAnimating()
                        self.spinner.alpha = 1
                    })
                } else {
                    self.spinner.stopAnimating()
                    self.spinner.alpha = 1
                }
                switch outcome {
                case .ready(let photo):
                    self.liveView.livePhoto = photo
                    self.loadFailed = false
                    // 自动播放实况：开关开时就绪后播一次（默认关，长按仍可随时播）。
                    // 没点开的自动播默认静音，只有灯箱里的自动播带声。
                    if BearyLivePhotoAutoplay.shouldAutoplay, !UIAccessibility.isReduceMotionEnabled {
                        self.play(withSound: self.autoplayWithSound, haptic: false)
                    }
                case .notSynced:
                    self.currentLiveKey = nil
                    self.waitingForSync = true
                case .failed:
                    self.currentLiveKey = nil
                    self.loadFailed = true
                case .cancelled:
                    self.clear()
                    return
                }
                self.updateAccessibility()
            }
        }
        observeViewport()
    }

    func clear() {
        loadToken += 1
        lease?.cancel()
        endLoading()
        currentLiveKey = nil
        pendingStaticKey = nil
        pendingLiveKey = nil
        loadFailed = false
        waitingForSync = false
        lastReplayEvidence = nil
        stillToken = nil
        spinner.layer.removeAllAnimations()
        spinner.stopAnimating()
        spinner.alpha = 1
        badgeView.layer.removeAllAnimations()
        badgeView.isHidden = true
        badgeView.alpha = 1
        liveView.stopPlayback()
        liveView.livePhoto = nil
        liveView.isMuted = true
        isHidden = true
        suppressTapUntil = nil
        updateAccessibility()
    }

    /// 长按播实况：已就绪即播；加载中已有转圈可见（不是空操作）；加载
    /// 失败时长按重试一次。返回 true 表示播了或触发了重试，false 表示
    /// 正在加载中（调用方不立抬手压制窗，点按照常）。
    /// 统一播放入口：每次开播前显式定静音，不依赖上次残留状态
    /// （自然播完不走 stopPlayback，残留有声会让下次自动播串声）。
    /// haptic 只许手动入口传 true（2026-12-22 Li 定）：自动播放不震，
    /// 长按/读屏主动播才震。震动收口在这里，调用方不再各自震，
    /// 防自动播误带震动、防手动双震。
    private func play(withSound: Bool, haptic: Bool) {
        if haptic { BearyHaptics.selection() }
        liveView.isMuted = !withSound
        liveView.startPlayback(with: .full)
    }

    /// 松手停播：PHLivePhotoView 停回静态帧，并落回默认静音。
    func stopPlayback() {
        liveView.stopPlayback()
        liveView.isMuted = true
    }

    @discardableResult
    func startPlayback() -> Bool {
        if let stillToken, !BearyImageLoader.shared.isLocalPhotoRetryCurrent(stillToken) {
            clear()
            return false
        }
        if liveView.livePhoto != nil {
            // Reduce Motion 不播（2026-12-15 Li 定）；长按仍算被消费，
            // 调用方照常压制抬手点按，不误进灯箱/多选。
            guard !UIAccessibility.isReduceMotionEnabled else { BearyHaptics.selection(); return true }
            // 主动播（长按/读屏）有声：解静音后重新开播。不能先 stop 再播——
            // stop 的结束回调可能晚于新播放到达，delegate 会把新播放重新静音。
            play(withSound: true, haptic: true)
            return true
        }
        if isLoading {
            return false
        }
        guard let staticKey = pendingStaticKey, let liveKey = pendingLiveKey else {
            return false
        }
        configure(staticKey: staticKey, liveKey: liveKey)
        BearyHaptics.selection()
        return true
    }
}

/// 自然播完/被打断也落回默认静音：这类结束不走 stopPlayback，
/// 不重置的话长按有声状态会残留到下一次自动播放。
extension BearyLivePhotoView: PHLivePhotoViewDelegate {
    func livePhotoView(_ livePhotoView: PHLivePhotoView,
                       didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
        livePhotoView.isMuted = true
    }
}
